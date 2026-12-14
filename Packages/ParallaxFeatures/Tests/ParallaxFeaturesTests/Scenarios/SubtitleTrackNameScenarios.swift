import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// How the subtitle menu names a Jellyfin film's tracks when the file titles them by their kind.
@MainActor
@Suite("Subtitle track names on a Jellyfin film", .timeLimit(.minutes(1)))
struct SubtitleTrackNameScenarios {
    private typealias Served = FakeJellyfinServer.SubtitleTrack
    private static let line = "1\n00:00:01,000 --> 00:00:02,000\nHello\n"

    @Test("a subtitle the file titles SDH or Forced is named by its language and badged so, one titled Signs & Songs keeps that after its language, and one with no language keeps its title")
    func kindTitlesGiveWayToTheLanguage() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, subtitles: [
                Served(language: "eng", title: "SDH - English - SUBRIP", .srt(Self.line), isEmbedded: true, streamTitle: "SDH"),
                Served(language: "eng", title: "Forced - English - SUBRIP", .srt(Self.line), isEmbedded: true, streamTitle: "Forced"),
                Served(language: "eng", title: "English - SUBRIP", .srt(Self.line), isEmbedded: true),
                Served(language: "fra", title: "Signs & Songs - French - SUBRIP", .srt(Self.line), isEmbedded: true,
                       streamTitle: "Signs & Songs"),
                Served(language: "und", title: "SDH - Undetermined - SUBRIP", .srt(Self.line), isEmbedded: true, streamTitle: "SDH"),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: try await world.session(on: den))
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(0), of: .seconds(162 * 60))
        let french = try #require(TrackDisplay.languageName("fra"))

        let menu = player.menu(.subtitles)
        #expect(menu.rows.map(\.title) == ["Off", "English", "English", "English", "\(french) — Signs & Songs", "SDH"])
        #expect(menu.rows.map(\.badges) == [[], ["SDH"], ["Forced"], [], [], ["SDH"]])
    }
}
