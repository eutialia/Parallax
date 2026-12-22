"""Rejects a style typed in the app outside Parallax/Style.

A view draws with the names in that folder, so a heading can't end up at three sizes on three
screens. A number is rejected wherever it is typed, not where it is drawn: given a name, returned
from a function or passed along, it would reach the screen unseen. 0 passes, 1 unless it is a
length, and a 2 that doubles or halves. A word like `.headline`, `.red` or `.easeOut` is rejected
the same way. Previews and `#if DEBUG` code never ship and are not read.
"""

import re
import subprocess
import sys
from pathlib import Path

STYLE = "Parallax/Style/"
# Code about bytes, pixels, the screen's mode or the network, skipped while it holds no view.
UNDRAWN = ("Parallax/Playback/", "Parallax/Imaging/", "Parallax/AppEnvironment+Live.swift")
VIEW = re.compile(r"\b(some View|UIView|CALayer|Shape)\b")
# Calls whose arguments share a word with a style.
UNSTYLED_CALLS = re.compile(r"([#@]available|\b(imageRef|impact))\([^()]*\)|\brelativeTo: \.\w+")

TEXT_STYLES = "(extraL|l)argeTitle2?|title[23]?|(sub)?headline|body|callout|footnote|caption2?"
WEIGHTS = "ultraLight|thin|light|regular|medium|semibold|bold|heavy|black"
HUES = "red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|gray|white|black|accentColor"
INKS = r"primary|secondary|tertiary|quaternary|quinary|tint(?!\()|system(?!\w*Label\b)[A-Z]\w+"
PAINTS = r"foregroundStyle|background|fill|stroke\w*|border|tint"
CURVES = r"spring|(interpolating|interactive)Spring|snappy|smooth|bouncy|ease(In|Out|InOut)|linear|curve[A-Z]\w+"
SIZES = "mini|small|medium|regular|large|extraLarge"
# `.word` with nothing before the dot, unless a `case` is matching it.
IMPLICIT = r"(?<![\w)\]?!}\\])(?<!\bcase )\."

STYLES = {
    "Fonts, letter spacing and case": "|".join((
        rf"({IMPLICIT}|\bFont\.|\bTextStyle\.)({TEXT_STYLES})\b|{IMPLICIT}(ultraLight|thin|semibold|bold|heavy)\b",
        rf"\bWeight\b|\bweight: [^,)\n]*\.({WEIGHTS})\b",
        r"\.(system|\w*[sS]ystemFont|preferredFont|scaledFont|custom)\(|\bUIFont[.(]",
        r"\.(tracking|kerning|textCase|fontWeight|fontDesign|fontWidth|weight|bold|italic|smallCaps|leading)\(",
        r"\.monospaced(Digit)?\(|\.width\(\s*\.",
    )),
    "Control sizes": rf"\bControlSize\b|\.(controlSize|imageScale)\b[^)\n]*\.({SIZES})\b",
    "Colors and materials": "|".join((
        rf"({IMPLICIT}|\bColor\.)({HUES}|{INKS})\b",
        rf"{IMPLICIT}(separator|bar|\w+Material)\b|\b(Material|UIBlurEffect)\b",
        r"\bColor\(\s*(\.|\"|(red|white|hue|light|uiColor|cgColor):)|withAlphaComponent\(",
        r"\bUIColor(\.|\s*\{|\(\s*(red|white|hue|named|displayP3Red):)",
        rf"\.({PAINTS})\([^()\n]*{IMPLICIT}(fill|link|placeholder|selection|background)\b",
        rf"(^\s*|\.)\w*[cC]olor = [^\n]*(?<![\w)\]])\.(?!clear\b)\w",
    )),
    "Shadows": r"\.shadow\(",
    "Animation curves": "|".join((
        rf"({IMPLICIT}|\bAnimation\.)({CURVES})\b|\.timingCurve\(|\bSpring\(",
        r"nimation\b[^;]{0,60}?(?<![\w)\]])\.default\b",
    )),
}
NUMBER = re.compile(r"(?<![\w$])(?<![\w)\]]\.)(0x[\da-fA-F_]+|\d[\d_]*(\.\d+)?([eE][+-]?\d+)?)")
LENGTH = (
    r"[pP]ad(ding)?|[iI]nset|[sS]pacing|[gG]ap|[wW]idth|[hH]eight|[rR]adius|[sS]troke|[sS]ize|[lL]ength"
    r"|[dD]uration|[dD]elay"
)
LENGTH_CALL = (
    r"padding|offset|contentMargins|frame(?=\((?!at:))|inset\w*|\w*EdgeInsets|blur|cornerRadius"
    r"|(?<!/ \.)(milli)?seconds"
)
ONE_AS_A_LENGTH = re.compile(
    rf"\b\w*({LENGTH})[XY]?(: \w+)?\s*[:=(]\s*-?$|\b({LENGTH_CALL})\([^()\n]*$|: (TimeInterval|Duration) = $"
    r"|\b(Space|Radius|IconSize|ControlHeight|metrics|m)\.\w+ [+-] $"
)


def blank(text):
    return re.sub(r"[^\n]", " ", text)


CODE = re.compile(r'//[^\n]*|/\*.*?\*/|"""|[^"/()]+|.', re.S)
QUOTED = re.compile(r'\\\(|\\.|"""|[^"\\]+|.', re.S)


def without_comments_and_strings(text):
    """Blanks them, keeping the code interpolated into a string."""
    out, i, strings = [], 0, []
    while i < len(text):
        quoted = strings and strings[-1]["parentheses"] == 0
        token = (QUOTED if quoted else CODE).match(text, i)[0]
        i += len(token)
        if quoted and token == strings[-1]["quote"]:
            strings.pop()
            out.append(token)
        elif quoted:
            strings[-1]["parentheses"] = int(token == "\\(")
            out.append(" (" if token == "\\(" else blank(token))
        elif token.startswith(("//", "/*")):
            out.append(blank(token))
        else:
            if token[0] == '"':
                strings.append({"quote": token, "parentheses": 0})
            elif strings:
                strings[-1]["parentheses"] += {"(": 1, ")": -1}.get(token, 0)
            out.append(token)
    return "".join(out)


def shipped(text):
    """Blanks `#Preview` blocks, `#if` lines, and the branch of an `#if` that needs DEBUG."""
    lines, depth, hidden, preview = [], 0, 0, None
    for line in text.split("\n"):
        word = line.strip()
        keep = False
        if preview is not None or (word.startswith("#Preview") and not hidden):
            preview = (preview or "") + re.sub(r"[^{}]", "", line)
            if line.startswith("}") or (preview and preview.count("{") == preview.count("}")):
                preview = None
        elif word.startswith("#if"):
            depth += 1
            if not hidden and "DEBUG" in word and "!DEBUG" not in word and "||" not in word:
                hidden = depth
        elif word.startswith("#else"):
            hidden = 0 if hidden == depth else hidden
        elif word.startswith("#endif"):
            hidden = 0 if hidden == depth else hidden
            depth -= 1
        else:
            keep = not hidden
        lines.append(line if keep else blank(line))
    return UNSTYLED_CALLS.sub(lambda m: blank(m[0]), "\n".join(lines))


def is_style(text, number):
    before = text[max(0, number.start() - 80) : number.start()]
    value = float(int(number[1], 0)) if number[1].startswith("0x") else float(number[1].replace("_", ""))
    if value == 1:
        return bool(ONE_AS_A_LENGTH.search(before)) and re.match(r"\s*([,;:)/\n]|\Z)", text[number.end() :]) is not None
    return value != 0 and not (value == 2 and re.search(r"[*/]\s*$", before))


def styles_in(raw, name):
    """The kind and the character offset of each style typed in the file."""
    text = shipped(without_comments_and_strings(raw))
    if name.startswith(STYLE) or name.startswith(UNDRAWN) and not VIEW.search(text):
        return []
    found = [(kind, m.end()) for kind, pattern in STYLES.items() for m in re.finditer(pattern, text, re.M)]
    return found + [("Numbers", m.end()) for m in NUMBER.finditer(text) if is_style(text, m)]


def main():
    root = Path(subprocess.check_output(["git", "rev-parse", "--show-toplevel"], text=True).strip())
    report = {}
    for path in sorted((root / "Parallax").rglob("*.swift")):
        name, raw = str(path.relative_to(root)), path.read_text()
        for kind, at in styles_in(raw, name):
            line = raw.count("\n", 0, at)
            report.setdefault(kind, {})[f"{name}:{line + 1}: {raw.splitlines()[line].strip()}"] = None

    for kind, lines in report.items():
        print(f"{kind}:", *lines, sep="\n", file=sys.stderr)
    if report:
        sys.exit(
            f"Use a name from {STYLE}, or add one there. A number that has nothing to do with how the app"
            " looks or feels doesn't belong in a view: put it in a package. A word that isn't a style"
            " passes with its type in front: ItemSort.Field.title."
        )


if __name__ == "__main__":
    main()
