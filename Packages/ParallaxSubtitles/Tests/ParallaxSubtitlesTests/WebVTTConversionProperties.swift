import Foundation
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxSubtitles

/// WebVTT files with everything a cue can sit among: a titled signature, an X-TIMESTAMP-MAP
/// header, cue identifiers, NOTE, STYLE and REGION blocks, cue settings, and cues timed past
/// the hundred hours a timestamp may name, and blank lines left out between cues.
@Suite("WebVTT conversion", .timeLimit(.minutes(1)))
struct WebVTTConversionProperties {

    private static let cases = 500

    private struct Block {
        let lines: [String]
        /// Nil for a block that is no cue, or a cue the converter must leave out.
        let cue: GeneratedCue?
        let settings: String

        /// Whether the blank line before `next` can be left out: two cues, `next` with nothing but
        /// a number above its timing, and this one not ending in a number, which would read as that.
        func mayRunInto(_ next: Block) -> Bool {
            guard let cue, next.cue != nil else { return false }
            return (next.lines[0].contains("-->") || Int(next.lines[0]) != nil) && !cue.endsInANumber
        }
    }

    private static let settingTokens = [
        "align:start", "align:end", "align:left", "align:right", "align:center", "align:",
        "position:25%", "position:80%", "position:nan%", "position:1e20%", "line:5%", "line:50%", "line:90%",
        "line:90%,end", "line:0", "line:-1", "line:,end", "line:1e999%", "vertical:rl", "size:50%",
    ]

    private static let commentLines = [
        "::cue { color: yellow }", "id:r1", "00:00:01.000 --> 00:00:02.000", "a comment", "not a cue",
    ]

    private static func cueBlock(_ random: inout SeededGenerator) -> Block {
        let cue = GeneratedCue.cue(&random)
        let pastTheLimit = Int.random(in: 0..<8, using: &random)
        let start = pastTheLimit == 0 ? cue.start + 360_000_000 : cue.start
        let end = pastTheLimit <= 1 ? cue.end + 360_000_000 : cue.end
        let short = Bool.random(using: &random)
        let settings = (0..<[0, 0, 1, 2, 3].randomElement(using: &random)!)
            .map { _ in settingTokens.randomElement(using: &random)! }.joined(separator: " ")
        let timing = GeneratedCue.timestamp(start, mark: GeneratedFile.mark(&random), short: short) + " --> "
            + GeneratedCue.timestamp(end, mark: GeneratedFile.mark(&random), short: short)
            + (settings.isEmpty ? "" : " " + settings)
        let number = Int.random(in: 0...999, using: &random)
        let identifier = [[], [], ["cue-\(number)"], ["\(number)"]].randomElement(using: &random)!
        return Block(lines: identifier + [timing] + cue.lines, cue: pastTheLimit <= 1 ? nil : cue, settings: settings)
    }

    private static func commentBlock(_ random: inout SeededGenerator) -> Block {
        let first = ["NOTE", "NOTE a comment", "STYLE", "REGION"].randomElement(using: &random)!
        let body = (0..<Int.random(in: 0...2, using: &random)).map { _ in commentLines.randomElement(using: &random)! }
        return Block(lines: [first] + body, cue: nil, settings: "")
    }

    private static func file(_ random: inout SeededGenerator) -> (text: String, blocks: [Block]) {
        let ending = GeneratedFile.lineEndings.randomElement(using: &random)!
        let blocks = (0..<Int.random(in: 1...20, using: &random)).map { _ in
            Int.random(in: 0..<4, using: &random) == 0 ? commentBlock(&random) : cueBlock(&random)
        }
        let header = ["WEBVTT" + (Bool.random(using: &random) ? " - A title" : "")]
            + (Bool.random(using: &random) ? ["X-TIMESTAMP-MAP=MPEGTS:900000,LOCAL:00:00:00.000"] : [])
        let blank = { (random: inout SeededGenerator) in
            String(repeating: ending, count: Int.random(in: 0..<5, using: &random) == 0 ? 3 : 2)
        }
        // Only a cue may follow the signature without a blank line: a comment there is not a
        // block of its own.
        let startsWithACue = blocks[0].lines[0].contains("-->") || blocks[0].lines.count > 1 && blocks[0].lines[1].contains("-->") && blocks[0].lines[0].hasPrefix("cue-")
        var text = GeneratedFile.byteOrderMark(&random) + header.joined(separator: ending)
            + (startsWithACue && Bool.random(using: &random) ? ending : blank(&random))
        for (number, block) in blocks.enumerated() {
            text += block.lines.joined(separator: ending)
            if number == blocks.count - 1 {
                text += Bool.random(using: &random) ? ending : ""
            } else {
                text += block.mayRunInto(blocks[number + 1]) && Bool.random(using: &random) ? ending : blank(&random)
            }
        }
        return (text, blocks)
    }

    private static func withoutPlacement(_ text: String) -> String {
        guard text.hasPrefix("{\\an"), let close = text.firstIndex(of: "}") else { return text }
        return String(text[text.index(after: close)...])
    }

    @Test("every cue inside a hundred hours comes out once, in file order, with its times and its lines, and nothing else does")
    func onlyCuesComeOut() {
        var random = SeededGenerator(seed: 0x76_7474)
        for run in 0..<Self.cases {
            let file = Self.file(&random)
            let kept = file.blocks.filter { $0.cue != nil }

            let events = WebVTTToASSConverter.events(from: file.text)

            let context = "run \(run): \(file.text.debugDescription)"
            #expect(events.map(\.start) == kept.map { $0.cue!.event.start }, "\(context)")
            #expect(events.map(\.end) == kept.map { $0.cue!.event.end }, "\(context)")
            #expect(events.map { Self.withoutPlacement($0.text) } == kept.map { $0.cue!.event.text }, "\(context)")
            for (event, block) in zip(events, kept) where block.settings.isEmpty {
                #expect(event.text == block.cue!.event.text, "\(context)")
            }
        }
    }

    /// Percentages on and either side of the band cuts at a third and two thirds, and the ends.
    private static func percent(_ random: inout SeededGenerator) -> Double {
        Bool.random(using: &random)
            ? [0, 32.99, 33, 66.99, 67, 100].randomElement(using: &random)!
            : Double.random(in: 0...100, using: &random)
    }

    /// A line at under a third of the picture sits in the top row, under two thirds in the
    /// middle, and further down or unset at the bottom; the alignment picks the column.
    @Test("a cue placed by percentages from 0 to 100 is anchored in the cell its line and alignment name and lands inside the picture")
    func percentagesLandOnThePicture() throws {
        var random = SeededGenerator(seed: 0x70_6F73)
        let block = try Regex(#"\{\\an([1-9])(?:\\pos\((-?\d+),(-?\d+)\))?\}"#)
        let columns = ["start": 1, "left": 1, "center": 2, "end": 3, "right": 3]
        for run in 0..<Self.cases {
            let line = Self.percent(&random), position = Self.percent(&random)
            let align = ["start", "center", "end", "left", "right"].randomElement(using: &random)!
            let (hasLine, hasPosition, hasAlign) = (Bool.random(using: &random), Bool.random(using: &random), Bool.random(using: &random))
            let tokens = (hasLine ? ["line:\(line)%"] : []) + (hasPosition ? ["position:\(position)%"] : []) + (hasAlign ? ["align:" + align] : [])
            guard tokens.isEmpty == false else { continue }

            let placed = WebVTTToASSConverter.override(for: WebVTTToASSConverter.settings(from: tokens.joined(separator: " ")))

            let context = "run \(run): \(tokens) placed \(String(describing: placed))"
            let match = try #require(try placed.flatMap { try block.wholeMatch(in: $0) }, "\(context)")
            let cell = try #require(match.output[1].substring.flatMap { Int($0) }, "\(context)")
            let row = hasLine ? (line < 33 ? 2 : line < 67 ? 1 : 0) : 0
            #expect((cell - 1) / 3 == row, "\(context)")
            #expect((cell - 1) % 3 + 1 == (hasAlign ? columns[align]! : 2), "\(context)")
            if let x = match.output[2].substring.flatMap({ Int($0) }), let y = match.output[3].substring.flatMap({ Int($0) }) {
                #expect((0...ASSScriptBuilder.playResX).contains(x), "\(context)")
                #expect((0...ASSScriptBuilder.playResY).contains(y), "\(context)")
            }
        }
    }

    /// 13 rows of 48 units between margins of 36: the upper six are laid from the top, the others
    /// from the bottom, so the 24 units left over fall between them.
    @Test("a cue placed by row number is laid on that row, counted from the bottom when negative, and one on or past the first or last row stacks with unplaced cues")
    func rowNumbersLandOnTheirRow() {
        for number in -30...30 {
            let row = min(max(number < 0 ? 13 + number : number, 0), 12)
            let expected = switch row {
            case 0: #"{\an8}"#
            case 12: #"{\an2}"#
            case ..<6: #"{\an8\pos(640,\#(36 + 48 * row))}"#
            default: #"{\an2\pos(640,\#(684 - 48 * (12 - row)))}"#
            }

            #expect(WebVTTToASSConverter.override(for: WebVTTToASSConverter.settings(from: "line:\(number)")) == expected, "line:\(number)")
        }
    }

    @Test("a line or position setting that is not a number, a percentage outside 0 to 100, or a position without its percent sign places nothing")
    func unreadableSettingsPlaceNothing() {
        var random = SeededGenerator(seed: 0x62_6164)
        let unreadable = ["", "%", "abc%", "nan%", "inf%", "-inf%", "1e999%", "1e20%", "100.5%", "-1%", "50%%", "%50", "fifty"]
        for run in 0..<Self.cases {
            let position = "position:" + (unreadable + ["50"]).randomElement(using: &random)!
            let line = "line:" + unreadable.randomElement(using: &random)!
            let raw = [position, line].shuffled(using: &random).joined(separator: " ")

            let settings = WebVTTToASSConverter.settings(from: raw)

            #expect(settings.isEmpty, "run \(run): \(raw)")
            #expect(WebVTTToASSConverter.override(for: settings) == nil, "run \(run): \(raw)")
        }
    }
}
