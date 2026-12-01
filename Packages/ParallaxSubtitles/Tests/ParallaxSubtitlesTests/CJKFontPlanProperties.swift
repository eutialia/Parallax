import Foundation
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxSubtitles

/// Track language tags as players and servers spell them, and subtitle lines in the four CJK
/// writing systems with the Latin, punctuation and transliteration marks around them.
@Suite("CJK language", .timeLimit(.minutes(1)))
struct CJKFontPlanProperties {

    private static let cases = 500

    private static let primaries = ["ja", "jpn", "ko", "kor", "zh", "chi", "zho", "cmn", "yue", "en", "mn", "mon", "jp", "kr"]
    /// Region and script subtags, and near-misses that only contain one.
    private static let subtags = [
        "hant", "tw", "hk", "mo", "hans", "cn", "sg", "latn", "mong", "us", "x",
        "twn", "hantx", "chn", "hansa", "mon", "mog", "sgp", "hkg",
    ]

    private static func spelled(_ subtags: [String], _ random: inout SeededGenerator) -> String {
        subtags.map { subtag in
            String(subtag.map { Bool.random(using: &random) ? Character($0.uppercased()) : $0 })
        }.reduce("") { tag, subtag in
            tag.isEmpty ? subtag : tag + (Bool.random(using: &random) ? "-" : "_") + subtag
        }
    }

    private static func tag(_ random: inout SeededGenerator) -> [String] {
        [primaries.randomElement(using: &random)!] + (0..<Int.random(in: 0...3, using: &random)).map { _ in subtags.randomElement(using: &random)! }
    }

    @Test("a track's language tag reads the same in any case and with either separator")
    func tagsReadAlikeHoweverSpelled() {
        var random = SeededGenerator(seed: 0x74_6167)
        for run in 0..<Self.cases {
            let tag = Self.tag(&random)

            let canonical = CJKFontPlan.Language(hintTag: tag.joined(separator: "-"))

            #expect(CJKFontPlan.Language(hintTag: Self.spelled(tag, &random)) == canonical, "run \(run): \(tag)")
        }
    }

    @Test("a subtag that only contains a region or script code changes nothing, and a tag whose language is not Chinese, Japanese or Korean names none")
    func onlyWholeSubtagsCount() {
        var random = SeededGenerator(seed: 0x77_686F)
        let nearMisses = ["twn", "hantx", "chn", "hansa", "mon", "mog", "sgp", "hkg", "latn", "mong", "x"]
        for run in 0..<Self.cases {
            let tag = Self.tag(&random)
            let nearMiss = nearMisses.randomElement(using: &random)!
            let at = Int.random(in: 1...tag.count, using: &random)

            let padded = Array(tag[..<at]) + [nearMiss] + Array(tag[at...])

            let context = "run \(run): \(tag) with \(nearMiss)"
            #expect(CJKFontPlan.Language(hintTag: padded.joined(separator: "-")) == CJKFontPlan.Language(hintTag: tag.joined(separator: "-")), "\(context)")
            if ["en", "mn", "mon", "jp", "kr"].contains(tag[0]) {
                #expect(CJKFontPlan.Language(hintTag: tag.joined(separator: "-")) == nil, "\(context)")
            }
        }
    }

    /// Pieces of a subtitle line: Latin, Han shared by every region, CJK punctuation, the
    /// marks Chinese uses in transliterated names, kana, and hangul.
    private enum Piece: CaseIterable {
        case latin, han, punctuation, transliteration, kana, hangul

        var samples: [String] {
            switch self {
            case .latin: ["Hello", " ", "42", "!", "é"]
            case .han: ["東京", "次繁", "全員", "字"]
            case .punctuation: ["「", "」", "，", "。", "（"]
            case .transliteration: ["・", "ー", "゠", "･", "ｰ"]
            case .kana: ["これは", "ア", "ｱ", "ゝ"]
            case .hangul: ["한국어", "ㅡ", "가"]
            }
        }
    }

    private static func line(of pieces: [Piece], _ random: inout SeededGenerator) -> String {
        (0..<Int.random(in: 1...6, using: &random)).map { _ in
            pieces.randomElement(using: &random)!.samples.randomElement(using: &random)!
        }.joined()
    }

    @Test("a line with no CJK in it has no CJK language, and a line with kana or hangul is Japanese or Korean by whichever comes first, whatever the track")
    func decisiveLettersDecideTheLine() {
        var random = SeededGenerator(seed: 0x6C_696E)
        for run in 0..<Self.cases {
            let track = CJKFontPlan.Language.allCases.randomElement(using: &random)!
            let plain = Self.line(of: [.latin], &random)
            let mixed = Self.line(of: Piece.allCases, &random)

            #expect(CJKFontPlan.language(of: plain, trackDefault: track) == nil, "run \(run): \(plain)")
            let first = mixed.unicodeScalars.lazy.compactMap { scalar -> CJKFontPlan.Language? in
                if Piece.kana.samples.contains(where: { $0.unicodeScalars.contains(scalar) }) { return .japanese }
                if Piece.hangul.samples.contains(where: { $0.unicodeScalars.contains(scalar) }) { return .korean }
                return nil
            }.first
            if let first {
                #expect(CJKFontPlan.language(of: mixed, trackDefault: track) == first, "run \(run): \(mixed) in \(track)")
            }
        }
    }

    @Test("in a Japanese or Korean track a line of Han, punctuation and transliteration marks takes the track's language, and in a Chinese track it is never Japanese or Korean")
    func sharedCharactersKeepTheTrack() {
        var random = SeededGenerator(seed: 0x68_616E)
        for run in 0..<Self.cases {
            let track = CJKFontPlan.Language.allCases.randomElement(using: &random)!
            let line = Self.line(of: [.latin, .han, .punctuation, .transliteration], &random)
            guard line.unicodeScalars.contains(where: { CJKFontPlan.isCJKScalar($0.value) }) else { continue }

            let language = CJKFontPlan.language(of: line, trackDefault: track)

            let context = "run \(run): \(line) in \(track)"
            switch track {
            case .japanese, .korean: #expect(language == track, "\(context)")
            case .simplifiedChinese, .traditionalChinese: #expect(language == .simplifiedChinese || language == .traditionalChinese, "\(context)")
            }
        }
    }

    @Test("a track's own language tag decides its language whatever its lines")
    func theTagWins() {
        var random = SeededGenerator(seed: 0x68_696E)
        for run in 0..<Self.cases {
            let language = CJKFontPlan.Language.allCases.randomElement(using: &random)!
            let lines = (0..<Int.random(in: 0...12, using: &random)).map { _ in Self.line(of: Piece.allCases, &random) }

            #expect(CJKFontPlan.trackDefaultLanguage(lines: lines, hint: language.rawValue) == language, "run \(run): \(lines)")
        }
    }

    /// The cut is a quarter: kana lines at least a quarter of the Han-only lines are a real
    /// second language, fewer are a stray lyric. The generator sits on the cut and one off it.
    @Test("an untagged track is Japanese when its kana lines are at least a quarter of its Han-only lines, and not when they are fewer")
    func kanaClaimsATrackFromAQuarter() {
        var random = SeededGenerator(seed: 0x6B_616E)
        for run in 0..<Self.cases {
            let hanOnly = Int.random(in: 0...40, using: &random)
            let cut = (hanOnly + 3) / 4
            let kana = max(0, cut + [-1, 0, 0, 1].randomElement(using: &random)!)
            let lines = (0..<hanOnly).map { _ in Self.line(of: [.han, .latin], &random) + "字" }
                + (0..<kana).map { _ in Self.line(of: [.kana, .han], &random) + "の" }
                + (0..<Int.random(in: 0...3, using: &random)).map { _ in Self.line(of: [.latin], &random) }

            let language = CJKFontPlan.trackDefaultLanguage(lines: lines.shuffled(using: &random), hint: nil)

            let context = "run \(run): \(kana) kana lines, \(hanOnly) Han-only"
            #expect((language == .japanese) == (kana > 0 && kana * 4 >= hanOnly), "\(context)")
        }
    }
}
