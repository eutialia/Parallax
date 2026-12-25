import ParallaxCore
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import ParallaxPlayback
import Testing

/// Which subtitle a language asks for, over generated lists of tracks.
@Suite("Track settings")
struct TrackSettingsProperties {
    struct Case: Sendable {
        let language: String
        let tracks: [SubtitleTrack]
    }

    private static let tags: [String?] = ["zh-Hans", "zh_hant", "zh", "chi", "eng", "en-US", "ja", "und", nil]

    private static let cases: [Case] = {
        var random = SeededGenerator(seed: 0x111)
        return (0..<200).map { _ in
            Case(
                language: tags.compactMap(\.self).filter { $0 != "und" }.randomElement(using: &random)!,
                tracks: (0..<Int.random(in: 0...5, using: &random)).map { index in
                    SubtitleTrack(
                        id: .jellyfinStream(index), displayName: "\(index)", languageCode: tags.randomElement(using: &random)!,
                        isForced: Int.random(in: 0..<4, using: &random) == 0,
                        isBurnedIn: Int.random(in: 0..<4, using: &random) == 0)
                }
            )
        }
    }()

    @Test("The subtitle a language asks for is in that language, neither forced nor painted in, in the same script when one is, the first such, and missing only when none qualifies",
          arguments: cases)
    func picksTheFirstBestTrack(_ given: Case) {
        var settings = TrackSettings()
        settings.subtitles = .language(given.language)
        let usable = given.tracks.filter {
            !$0.isForced && !$0.isBurnedIn && TrackLanguage.matches($0.languageCode, given.language)
        }
        let sameScript = usable.filter { TrackLanguage.script($0.languageCode) == TrackLanguage.script(given.language) }

        #expect(settings.subtitleTrack(among: given.tracks) == (sameScript.isEmpty ? usable : sameScript).first)
    }
}
