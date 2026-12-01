import CoreMedia
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import ParallaxPlaybackTestSupport
import Testing

@MainActor
@Suite("Scrub bar", .timeLimit(.minutes(1)))
struct PlayerScrubBarScenarios {
    @Test("a beat past the stream's end fills the bar without running past it, and a preview past either end stops at it")
    func theBarStaysOnTheTrack() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        let runtime = Duration.seconds(10200)
        try await world.streamIsReady(duration: runtime)

        try await world.streamPlays(at: .seconds(10230), of: runtime)
        #expect(player.virtualFraction == 1)
        #expect(player.concreteFraction == 1)

        player.beginPreview(at: .seconds(-40))
        #expect(player.virtualFraction == 0)
        player.beginPreview(at: .seconds(20_000))
        #expect(player.virtualFraction == 1)
    }
}
