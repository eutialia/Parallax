import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

/// What the player's transport, scrub bar and failure scrims say, and which of their buttons
/// show.
@MainActor
@Suite("The player's words", .timeLimit(.minutes(1)))
struct PlayerWordsScenarios {
    private static let ranRuntime = Duration.seconds(162 * 60)

    @Test("an episode's transport names Previous episode, Play or Pause and Next episode, and the first episode can't go back")
    func anEpisodesTransport() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode != nil }

        #expect(player.previousEpisodeButton == PlayerTransportButton(accessibilityLabel: "Previous episode", isEnabled: false))
        #expect(player.nextEpisodeButton == PlayerTransportButton(accessibilityLabel: "Next episode", isEnabled: true))
        #expect(player.playPauseButton.accessibilityLabel == "Pause")

        player.togglePlayPause()

        #expect(player.playPauseButton.accessibilityLabel == "Play")
    }

    @Test("a middle episode can go back and on, and the last episode can go back but not on",
          arguments: [("Severance S1E2", true), ("Severance S1E3", false)])
    func theEpisodeButtonsFollowTheSeries(episode: String, hasNext: Bool) async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play(episode, on: den)
        let player = try await world.openPlayer()
        try await world.until { player.previousEpisode != nil }

        #expect(player.previousEpisodeButton?.isEnabled == true)
        #expect(player.nextEpisodeButton?.isEnabled == hasNext)
    }

    @Test("a film's transport is Play or Pause alone, and the scrub bar reads where it stands of the whole")
    func aFilmsTransportAndScrubBar() async throws {
        let (_, player) = try await openRan(at: .seconds(600))

        #expect(player.previousEpisodeButton == nil)
        #expect(player.nextEpisodeButton == nil)
        #expect(player.scrubberAccessibilityValue == "10:00 of 2:42:00")
    }

    @Test("the scrub bar reads nothing before the film's length is known")
    func scrubBarBeforeTheLength() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Ran", in: "Films", minutes: 162)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)

        let player = try await world.openPlayer()

        #expect(player.scrubberAccessibilityValue == "")
    }

    @Test("a film that stopped says why and offers Try again, Copy details and Close")
    func aStoppedFilmOffersRetry() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        world.nas.setFileSizeOutcome(.fails(FileShareError.notFound))

        let player = try await world.openPlayerToItsError()

        let scrim = try #require(player.stoppedScrim)
        #expect(scrim.title == "Playback stopped")
        #expect(scrim.message == "Couldn't find that item.")
        #expect(scrim.details == "source: notFound")
        #expect(scrim.retry == "Try again")
        #expect(scrim.copyDetails == "Copy details")
        #expect(scrim.dismiss == "Close")
    }

    @Test("a file the device can't play stops without Try again, since trying again plays the same file")
    func anUnplayableFileOffersNoRetry() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(contents: Data(repeating: 0x5A, count: 64))

        let player = try await world.openPlayerToItsError()

        let scrim = try #require(player.stoppedScrim)
        #expect(scrim.message == "This file's format isn't supported on this device.")
        #expect(scrim.retry == nil)
        #expect(scrim.dismiss == "Close")
    }

    @Test("an audio switch the server refuses says so over the film, and offers Try again and Keep current track")
    func aRefusedSwitchsScrim() async throws {
        let (world, player) = try await openRan(at: .seconds(600))
        #expect(player.trackSwitchScrim == nil)
        let english = try #require(player.availableAudioTracks.first { $0.displayName == "English" })

        den.failNextPlaybackInfo()
        await player.selectAudioTrack(english)

        let scrim = try #require(player.trackSwitchScrim)
        #expect(scrim.title == "Couldn't switch audio")
        #expect(scrim.message.hasPrefix("The English source didn't respond. Playback stayed on Japanese"))
        #expect(scrim.retry == "Try again")
        #expect(scrim.copyDetails == nil)
        #expect(scrim.dismiss == "Keep current track")
        #expect(player.stoppedScrim == nil)
        #expect(world.engine.isPlayingNow)
    }

    private let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        .movie("Ran", in: "Films", minutes: 162)
        .streams("Ran", by: .transcode, audio: [
            FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
            FakeJellyfinServer.AudioTrack(language: "eng", title: "English"),
        ])

    /// Ran by transcode in Japanese with English beside it, playing at `position`.
    private func openRan(at position: Duration) async throws -> (AppWorld, PlayerViewModel) {
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: position, of: Self.ranRuntime)
        return (world, player)
    }
}
