import Foundation
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxSubtitles

/// Authored ASS scripts as fansub tools write them: either line ending, the Format columns in
/// any order, fonts nobody ships, and dialogue that mixes scripts and changes font inline.
@Suite("Authored font substitution", .timeLimit(.minutes(1)))
struct AuthoredFontSubstitutionProperties {

    private static let cases = 300

    private static let fontNames = [
        "Arial", "MS Mincho", "SimHei", "Times New Roman", "@DFKai-SB", "Open Sans", "微软雅黑", "宋体",
        "Noto Sans", "Hiragino Mincho ProN",
    ]
    private static let styleValues = [
        "Fontsize": "28", "PrimaryColour": "&H0000FFFF", "Bold": "0", "Alignment": "7", "MarginV": "20",
    ]
    private static let eventValues = [
        "Layer": "0", "Start": "0:00:01.00", "End": "0:00:03.00", "Name": "", "MarginL": "0", "Effect": "",
    ]
    private static let text = ["Hello", "这是简体", "これは", "สวัสดี", " ", ", and a comma", "{\\i1}", "{\\fn}", "\\N", "\\"]
    private static let hints: [String?] = [nil, "ja", "zh-Hans", "zh-Hant"]

    private struct Script {
        let text: String
        let lineEnding: String
        let fontColumn: Int
        let textColumn: Int
        let styleNameColumn: Int
        let eventStyleColumn: Int
        /// Every font the script names, in a style or inline.
        let fonts: Set<String>

    }

    /// Split on the scalar: Swift reads CRLF as one character.
    private static func lines(of script: String) -> [String] {
        script.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String(String.UnicodeScalarView($0)) }
    }

    private static func script(_ random: inout SeededGenerator) -> Script {
        var fonts: Set<String> = []
        func font(_ random: inout SeededGenerator) -> String {
            let name = fontNames.randomElement(using: &random)!
            fonts.insert(name.hasPrefix("@") ? String(name.dropFirst()) : name)
            return name
        }

        let styleColumns = (["Name", "Fontname"] + styleValues.keys.sorted()).shuffled(using: &random)
        let styles = (0..<Int.random(in: 1...4, using: &random)).map { "S\($0)" }
        var lines = ["[Script Info]", "; written by a property", "ScriptType: v4.00+", "PlayResX: 640", "PlayResY: 360", ""]
        lines += ["[V4+ Styles]", "Format: " + styleColumns.joined(separator: ", ")]
        for style in styles {
            let row = styleColumns.map { $0 == "Name" ? style : $0 == "Fontname" ? font(&random) : styleValues[$0]! }
            lines.append("Style: " + row.joined(separator: ","))
        }

        let eventColumns = (["Style"] + eventValues.keys.sorted()).shuffled(using: &random) + ["Text"]
        lines += ["", "[Events]", "Format: " + eventColumns.joined(separator: ", ")]
        for _ in 0..<Int.random(in: 1...8, using: &random) {
            let said = (0..<Int.random(in: 1...8, using: &random)).map { _ in
                Int.random(in: 0..<8, using: &random) == 0 ? "{\\fn\(font(&random))}" : text.randomElement(using: &random)!
            }.joined()
            let row = eventColumns.map { $0 == "Style" ? styles.randomElement(using: &random)! : $0 == "Text" ? said : eventValues[$0]! }
            lines.append((Int.random(in: 0..<8, using: &random) == 0 ? "Comment: " : "Dialogue: ") + row.joined(separator: ","))
        }

        let ending = Bool.random(using: &random) ? "\n" : "\r\n"
        return Script(
            text: lines.joined(separator: ending) + ending, lineEnding: ending,
            fontColumn: styleColumns.firstIndex(of: "Fontname")!, textColumn: eventColumns.count - 1,
            styleNameColumn: styleColumns.firstIndex(of: "Name")!, eventStyleColumn: eventColumns.firstIndex(of: "Style")!,
            fonts: fonts)
    }

    private static func fields(_ line: String, upTo column: Int = .max) -> [String] {
        line.unicodeScalars.drop { $0 != ":" }.dropFirst().filter { $0 != "\r" }
            .split(separator: ",", maxSplits: column, omittingEmptySubsequences: false).map { String(String.UnicodeScalarView($0)) }
    }

    private static let shipped = Set(SubtitleFontBundle.fileURLs.flatMap(ShippedFace.faces(of:)).map(\.familyName))

    private static func unmarked(_ name: String) -> String {
        name.hasPrefix("@") ? String(name.dropFirst()) : name
    }

    /// For each character a field shows, whether the font in force names itself with `@`.
    /// A bare `\fn` goes back to the style's font.
    private static func turned(in field: String, styleIsVertical: Bool) -> [Bool] {
        var vertical = styleIsVertical
        var out: [Bool] = []
        for token in SubtitleFontTagger.tokenize(field) {
            switch token {
            case .override(let block):
                for name in block.dropFirst().dropLast().components(separatedBy: "\\fn").dropFirst() {
                    let name = name.prefix { $0 != "\\" }
                    vertical = name.isEmpty ? styleIsVertical : name.hasPrefix("@")
                }
            case .character(let character) where character != "\u{2060}": out.append(vertical)
            case .character, .escaped, .lineBreak: break
            }
        }
        return out
    }

    @Test("substitution changes font names and adds font tags, every character keeps the @ of the font it is under, and every other byte of the script stays")
    func onlyFontNamesChange() {
        var random = SeededGenerator(seed: 0x73_7562)
        for run in 0..<Self.cases {
            let script = Self.script(&random)
            let scan = ASSScriptScan.scan(script: script.text)
            let plan = SubtitleFontPlan.build(
                lines: scan.plainLines, styleFamily: SubtitleFontBundle.sansFamily,
                languageHint: Self.hints.randomElement(using: &random)!)

            let out = AuthoredFontSubstitution.applied(to: script.text, plan: plan, scan: scan)

            let context = "run \(run): \(script.text.debugDescription)"
            let before = Self.lines(of: script.text), after = Self.lines(of: out)
            #expect(after.count == before.count, "\(context)")
            var verticalStyles: Set<String> = []
            for (old, new) in zip(before, after) {
                if old.hasPrefix("Style:") {
                    var was = Self.fields(old), now = Self.fields(new)
                    let font = (was: was[script.fontColumn].trimmingCharacters(in: .whitespaces), now: now[script.fontColumn])
                    #expect(Self.shipped.contains(Self.unmarked(font.now)), "\(context)")
                    #expect(font.now.hasPrefix("@") == font.was.hasPrefix("@"), "\(context)")
                    if font.was.hasPrefix("@") {
                        verticalStyles.insert(was[script.styleNameColumn].trimmingCharacters(in: .whitespaces))
                    }
                    was.remove(at: script.fontColumn)
                    now.remove(at: script.fontColumn)
                    #expect(now == was, "\(context)")
                } else if old.hasPrefix("Dialogue:") {
                    let was = Self.fields(old, upTo: script.textColumn), now = Self.fields(new, upTo: script.textColumn)
                    #expect(now.dropLast() == was.dropLast(), "\(context)")
                    let shown = { (field: String) in
                        SubtitleFontTagger.plainLines(of: field).map { $0.replacingOccurrences(of: "\u{2060}", with: "") }
                    }
                    #expect(shown(now[script.textColumn]) == shown(was[script.textColumn]), "\(context)")
                    #expect(new.hasSuffix("\r") == old.hasSuffix("\r"), "\(context)")
                    let resets = { (field: String) in field.components(separatedBy: "{\\fn}").count }
                    #expect(resets(now[script.textColumn]) >= resets(was[script.textColumn]), "\(context): a bare reset got a name")
                    for block in SubtitleFontTagger.tokenize(now[script.textColumn]) {
                        guard case .override(let block) = block else { continue }
                        for name in block.dropFirst().dropLast().components(separatedBy: "\\fn").dropFirst() where !name.isEmpty {
                            #expect(Self.shipped.contains(Self.unmarked(name)), "\(context): \(new.debugDescription)")
                        }
                    }
                    let vertical = verticalStyles.contains(was[script.eventStyleColumn].trimmingCharacters(in: .whitespaces))
                    #expect(
                        Self.turned(in: now[script.textColumn], styleIsVertical: vertical)
                            == Self.turned(in: was[script.textColumn], styleIsVertical: vertical),
                        "\(context): \(new.debugDescription)")
                } else {
                    #expect(new == old, "\(context)")
                }
            }
        }
    }

    private static let inlinePieces = [
        "Hello", "这是简体", "これは", "สวัสดี", " ", "\\N", "\\", "{\\i1}", "{\\fn}", "{\\r}", "{\\rAlt}", "{\\b1\\fnArial}",
        "{\\fnSimHei}", "{\\fn@MS Mincho}", "{\\fnTimes New Roman\\i1}", "{\\fnArial\\fnSimSun}",
    ]

    private static let cjkFaces = Set(CJKFontPlan.Language.allCases.flatMap { language in
        SubtitleFontBundle.Design.allCases.map { SubtitleFontBundle.family(design: $0, script: .cjk(language)) }
    })

    /// Each font a field changes to by name, with the text shown until the font changes again.
    /// Of two names in one block, the second is the one in force.
    private static func inlineFonts(in field: String) -> [(name: String, text: String)] {
        var fonts: [(name: String, text: String)] = []
        var open: (name: String, text: String)?
        for token in SubtitleFontTagger.tokenize(field) {
            switch token {
            case .override(let block) where block.contains("\\fn") || block.contains("\\r"):
                if let open { fonts.append(open) }
                let name = block.dropFirst().dropLast().components(separatedBy: "\\fn").last.map { $0.prefix { $0 != "\\" } } ?? ""
                open = block.contains("\\fn") && !name.isEmpty ? (String(name), "") : nil
            case .character(let character): open?.text.append(character)
            case .override, .escaped, .lineBreak: break
            }
        }
        if let open { fonts.append(open) }
        return fonts
    }

    @Test("an inline font change draws from the track's CJK face when the text under it holds CJK, and from a Latin face when it holds none")
    func inlineFontsFollowTheirText() {
        var random = SeededGenerator(seed: 0x69_6E6C)
        for run in 0..<Self.cases {
            let field = (0..<Int.random(in: 1...10, using: &random)).map { _ in Self.inlinePieces.randomElement(using: &random)! }.joined()
            let plan = SubtitleFontPlan.build(
                lines: SubtitleFontTagger.plainLines(of: field) + ["这是简体"], styleFamily: SubtitleFontBundle.sansFamily,
                languageHint: Self.hints.randomElement(using: &random)!)

            let out = AuthoredFontSubstitution.substitutedInlineNames(in: field, plan: plan)

            for font in Self.inlineFonts(in: out) {
                let holdsCJK = font.text.unicodeScalars.contains { CJKFontPlan.isCJKScalar($0.value) }
                #expect(Self.cjkFaces.contains(Self.unmarked(font.name)) == holdsCJK, "run \(run): \(field.debugDescription) -> \(out.debugDescription)")
            }
        }
    }

    @Test("the fonts read off a script are the ones its styles and its inline changes name")
    func requestedFamiliesAreTheOnesNamed() {
        var random = SeededGenerator(seed: 0x72_6571)
        for run in 0..<Self.cases {
            let script = Self.script(&random)

            #expect(ASSScriptScan.requestedFamilies(in: script.text) == script.fonts, "run \(run): \(script.text.debugDescription)")
        }
    }

    private static let sansWords = ["Sans", "Gothic", "ゴシック", "黑体", "黒", "고딕", "돋움", "굴림", "Hei", "Heiti", "YaHei"]
    private static let serifWords = [
        "Serif", "Mincho", "SimSun", "Songti", "Myeongjo", "明朝", "宋体", "細明體", "바탕",
        "Song", "Ming", "Times", "Georgia", "Garamond", "Roman", "Batang",
    ]
    /// Words that mean neither, some of them a serif or sans word with letters around it.
    private static let otherWords = [
        "Arial", "Open", "Pro", "N", "MS", "FZ", "Lan", "Ting", "W3", "Std", "Light",
        "Songbird", "Flaming", "Fahrenheit", "Romance", "Timeless",
    ]

    /// A font name as foundries spell one: words glued, or apart on a space, hyphen or underscore.
    /// Words in a script with no capitals are never glued, since nothing would mark where one ends.
    private static func fontName(_ words: [String], _ random: inout SeededGenerator) -> String {
        words.dropFirst().reduce(words[0]) { name, word in
            let latin = { (text: String) in text.unicodeScalars.allSatisfy(\.isASCII) }
            let glue = latin(word) && latin(String(name.last!)) ? ["", " ", "-", "_"] : [" ", "-", "_"]
            return name + glue.randomElement(using: &random)! + word
        }
    }

    @Test("a font name holding a sans word means sans whatever serif word it also holds, one holding only serif words means serif, any other means sans, and a leading @ changes nothing")
    func fontNamesKeepTheirDesign() {
        var random = SeededGenerator(seed: 0x64_7367)
        for run in 0..<Self.cases {
            let words = (0..<Int.random(in: 1...4, using: &random)).map { _ in
                [Self.sansWords, Self.serifWords, Self.otherWords, Self.otherWords].randomElement(using: &random)!.randomElement(using: &random)!
            }
            let name = Self.fontName(words, &random)

            let expected: SubtitleFontBundle.Design = words.contains(where: Self.sansWords.contains) ? .sans
                : words.contains(where: Self.serifWords.contains) ? .serif : .sans

            #expect(AuthoredFontSubstitution.design(forAuthoredName: name) == expected, "run \(run): \(name)")
            #expect(AuthoredFontSubstitution.design(forAuthoredName: "@" + name) == expected, "run \(run): @\(name)")
        }
    }
}
