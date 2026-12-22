#!/bin/bash
# Rejects a system text style or point size, letter spacing, text case, numeric corner radius, or a
# color or shade written at a call site.
# Each of those is a role, and a role is named once: fonts and casing in TypeScale.swift,
# colors, shapes, radii and spacing in DesignTokens.swift. Written inline, the same heading ended
# up at three sizes on three screens, and the player's quiet text at five strengths of white.
#
# scripts/design-tokens-baseline.txt lists the inline ones that predate this check. A line
# missing from it fails, and so does a listed line that is gone: move it to a token and
# delete it from the baseline. --write-baseline rewrites the list from the tree.

set -euo pipefail

if ! ROOT=$(git rev-parse --show-toplevel 2>/dev/null); then
    echo "ERROR: must be run inside a git checkout" >&2
    exit 1
fi
cd "$ROOT"

BASELINE=scripts/design-tokens-baseline.txt
STYLES='largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2'
PATTERN="\.font\(\.($STYLES)\b|\.system\(size:|\.scaledFont\(|\.tracking\(|\.kerning\(|\.textCase\(|cornerRadius: [0-9]"
PATTERN="$PATTERN|\.(white|black|playerInk)\.opacity\([^)]*[0-9]\.[0-9]|\bColor\((red|white|hue):"

current() {
    grep -rnE "$PATTERN" --include='*.swift' Parallax \
        | grep -vE '^Parallax/Features/Shared/(TypeScale|DesignTokens)\.swift:' \
        | sed -E 's/^([^:]+):[0-9]+:[[:space:]]*/\1\t/' \
        | grep -vE $'\t//' \
        | LC_ALL=C sort
}

if [ "${1:-}" = "--write-baseline" ]; then
    current > "$BASELINE"
    exit 0
fi

ADDED=$(LC_ALL=C comm -23 <(current) "$BASELINE")
GONE=$(LC_ALL=C comm -13 <(current) "$BASELINE")

if [ -n "$ADDED" ]; then
    echo "Inline type, color or shape values. Use a token from TypeScale.swift or DesignTokens.swift," >&2
    echo "or add the role there:" >&2
    echo "$ADDED" >&2
fi
if [ -n "$GONE" ]; then
    echo "Listed in $BASELINE but no longer in the tree. Delete these lines from it:" >&2
    echo "$GONE" >&2
fi
[ -z "$ADDED" ] && [ -z "$GONE" ]
