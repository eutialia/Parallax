import ParallaxCore
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import ParallaxPlayback
import ParallaxSubtitles
import Testing

/// The rows of the text subtitles stored in a file from a share, over generated tracks.
@MainActor
@Suite("Subtitle menu of a file from a share")
struct FileSubtitleMenuProperties {
    /// What a title reads as, spelled out apart from the code: the words shown after the
    /// language, and the marks it carries.
    private static let titles: [(title: String?, shown: String?, sdh: Bool, forced: Bool)] = [
        (nil, nil, false, false), ("", nil, false, false), (" \n", nil, false, false), ("SDH", nil, true, false),
        ("Forced", nil, false, true), ("Full", nil, false, false), ("Signs & Songs", "Signs & Songs", false, false),
        ("Forced Signs", "Forced Signs", false, true),
    ]

    @Test("each stored subtitle is a row named by its language, then by its telling title, else by its title alone, else by its place; and it is marked SDH or Forced when the file flags it or its title says so")
    func rowsAreNamedAndMarked() {
        var random = SeededGenerator(seed: 278)
        for run in 0..<1000 {
            let picked = (0..<Int.random(in: 0...5, using: &random)).map { _ in Self.titles.randomElement(using: &random)! }
            let subtitles = picked.enumerated().map { place, title in
                FileSubtitle(
                    stream: place + 2, format: [.ass, .srt].randomElement(using: &random)!, title: title.title,
                    language: [nil, "eng", "und"].randomElement(using: &random)!,
                    isForced: Bool.random(using: &random), isHearingImpaired: Bool.random(using: &random),
                    lines: SubtitleLineStream(format: .srt) { AsyncStream { $0.finish() } })
            }

            let rows = PlayerTrackMenus.fileSubtitleTracks(subtitles)

            #expect(rows.map(\.id) == subtitles.map { TrackID.fileStream($0.stream) }, "run \(run)")
            for (place, (row, (subtitle, title))) in zip(rows, zip(subtitles, picked)).enumerated() {
                let plain = title.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let expected = subtitle.language == "eng"
                    ? title.shown.map { "English — \($0)" } ?? "English"
                    : (plain?.isEmpty ?? true) ? "Subtitle \(place + 1)" : plain!
                #expect(row.displayName == expected, "run \(run): \(subtitle)")
                #expect(row.isSDH == (subtitle.isHearingImpaired || title.sdh), "run \(run): \(subtitle)")
                #expect(row.isForced == (subtitle.isForced || title.forced), "run \(run): \(subtitle)")
            }
        }
    }
}
