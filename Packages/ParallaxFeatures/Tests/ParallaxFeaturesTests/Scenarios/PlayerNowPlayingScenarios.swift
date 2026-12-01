import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Player Now Playing", .timeLimit(.minutes(1)))
struct PlayerNowPlayingScenarios {
    private static let episodeLength = Duration.seconds(50 * 60)

    private func openEpisode() async throws -> (AppWorld, PlayerViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [1])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        return (world, try await world.openPlayer())
    }

    @Test("the lock screen shows the episode by its own name, where it is and whether it plays, and follows a pause")
    func lockScreenFollowsTheEpisode() async throws {
        let (world, player) = try await openEpisode()
        #expect(player.title == "1. Severance S1E1")

        try await world.streamPlays(at: .seconds(600), of: Self.episodeLength)
        #expect(world.nowPlaying.shown == SpyNowPlaying.Update(position: 600, duration: 3000, rate: 1, defaultRate: 1, title: "Severance S1E1"))

        try await world.streamPauses(at: .seconds(605), of: Self.episodeLength)
        #expect(world.nowPlaying.shown == SpyNowPlaying.Update(position: 605, duration: 3000, rate: 0, defaultRate: 1, title: "Severance S1E1"))
    }

    @Test("at a picked speed the lock screen's clock counts at that speed from the pick on, and stands still while paused")
    func lockScreenCountsAtThePickedSpeed() async throws {
        let (world, player) = try await openEpisode()
        try await world.streamPlays(at: .seconds(600), of: Self.episodeLength)

        await player.setPlaybackRate(1.5)
        #expect(world.nowPlaying.shown == SpyNowPlaying.Update(position: 600, duration: 3000, rate: 1.5, defaultRate: 1.5, title: "Severance S1E1"))

        try await world.streamPlays(at: .seconds(615), of: Self.episodeLength)
        #expect(world.nowPlaying.shown == SpyNowPlaying.Update(position: 615, duration: 3000, rate: 1.5, defaultRate: 1.5, title: "Severance S1E1"))

        try await world.streamPauses(at: .seconds(620), of: Self.episodeLength)
        #expect(world.nowPlaying.shown == SpyNowPlaying.Update(position: 620, duration: 3000, rate: 0, defaultRate: 1.5, title: "Severance S1E1"))
    }

    @Test("closing the player takes it off the lock screen")
    func closingClearsTheLockScreen() async throws {
        let (world, _) = try await openEpisode()
        try await world.streamPlays(at: .seconds(600), of: Self.episodeLength)
        let nowPlaying = world.nowPlaying

        await world.closePlayer()

        #expect(nowPlaying.shown == nil)
        #expect(nowPlaying.clearCount == 1)
    }
}
