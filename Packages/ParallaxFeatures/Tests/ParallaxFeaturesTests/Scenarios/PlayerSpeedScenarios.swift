import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import Testing

/// The speed menu. The pick belongs to the player, so it outlives the stream it was made on.
@MainActor
@Suite("Player speed", .timeLimit(.minutes(1)))
struct PlayerSpeedScenarios {
    @Test("a speed picked on one episode carries into the next, and a title opened afresh plays at normal speed")
    func speedCarriesToTheNextEpisodeOnly() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10), of: .seconds(3000))
        try await world.until { player.nextEpisode != nil }

        await player.setPlaybackRate(1.5)
        #expect(world.engine.rate == 1.5)
        await player.playNextEpisode()

        try await world.until { world.engines.count == 2 && world.engine.rate == 1.5 }
        #expect(player.playbackRate == 1.5)
        try await world.closePlayerAndSlideOut()

        try await world.play("Heat", on: den)
        let heat = try await world.openPlayer()
        #expect(heat.playbackRate == 1)
        #expect(world.engine.rate == 1)
    }

    @Test("Try Again after a failed stream plays the new stream at the speed picked before")
    func retryKeepsTheSpeed() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10), of: .seconds(10200))
        await player.setPlaybackRate(2)
        world.streamFailsToDecode()
        try await world.until { if case .failed = player.phase { true } else { false } }

        await player.retry()

        try await world.until { world.engines.count == 2 && world.engine.rate == 2 }
        #expect(player.playbackRate == 2)
    }

    @Test("switching audio on a transcode keeps the picked speed on the stream that replaces it")
    func audioSwitchKeepsTheSpeed() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English"),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        await player.setPlaybackRate(1.25)

        await player.selectAudioTrack(try #require(player.availableAudioTracks.last))

        #expect(den.playbackRequests.count == 2)
        #expect(world.engines.count == 1)
        #expect(world.engine.rate == 1.25)
        #expect(player.playbackRate == 1.25)
    }
}
