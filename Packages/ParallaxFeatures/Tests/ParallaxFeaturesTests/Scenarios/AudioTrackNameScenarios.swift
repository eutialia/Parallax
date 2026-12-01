import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// How the audio menu names a Jellyfin film's tracks, and what it says each is made of.
@MainActor
@Suite("Audio track names on a Jellyfin film", .timeLimit(.minutes(1)))
struct AudioTrackNameScenarios {
    @Test("the audio menu names a track by the file's title for it, else its language, else the server's label without its Default mark, else its number; and says its codec and channels")
    func audioTracksAreNamedAndDescribed() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                .init(language: "eng", title: "English - Dolby TrueHD - 7.1 - Default", codec: "truehd",
                      streamTitle: "  Director's Commentary  ", channels: 8),
                .init(language: "jpn", title: "Japanese - Dolby Digital+ - 5.1", codec: "eac3", channels: 6),
                .init(language: nil, title: "  DTS-HD MA 7.1 - Default ", codec: "dts", channels: 8, profile: "DTS-HD MA"),
                .init(language: "und", title: "Mono mix", codec: "ac3", channels: 1),
                .init(language: nil, title: nil, codec: "pcm_s24le", channels: 2),
                .init(language: "", title: "  ", codec: "exotic", channels: 10),
                .init(language: "fra", title: nil, codec: "aac", channels: 3),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: try await world.session(on: den))
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(0), of: .seconds(162 * 60))

        let japanese = try #require(Locale.current.localizedString(forLanguageCode: "jpn"))
        let french = try #require(Locale.current.localizedString(forLanguageCode: "fra"))
        #expect(player.availableAudioTracks.map(\.displayName) == [
            "Director's Commentary", japanese, "DTS-HD MA 7.1", "Mono mix", "Track 5", "Track 6", french,
        ])
        #expect(player.availableAudioTracks.map(\.detailLabel) == [
            "TrueHD · 7.1", "Dolby Digital+ · 5.1", "DTS-HD MA · 7.1", "Dolby Digital · Mono", "PCM · Stereo",
            "EXOTIC · 10ch", "AAC · 2.1",
        ])
    }
}
