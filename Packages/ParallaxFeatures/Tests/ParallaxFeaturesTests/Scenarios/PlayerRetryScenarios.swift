import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// Try Again on a Jellyfin film that failed to open: it asks again the way the film was asked
/// for, with no more of the server than the failure left unanswered.
@MainActor
@Suite("Player Try Again", .timeLimit(.minutes(1)))
struct PlayerRetryScenarios {
    private func den() -> FakeJellyfinServer {
        FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .watch("Heat", minutes: 20)
    }

    @Test("Try Again after a Play from Beginning whose stream failed starts from the beginning again, without asking for the film's details again")
    func retryAfterStreamFailure() async throws {
        let den = den()
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        den.failNextPlaybackInfo()
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: try await world.session(on: den), fromBeginning: true)
        let player = try await world.openPlayerToItsError()

        den.holdResponses(to: .itemDetail)
        await player.retry()

        try await world.until { world.engines.count == 1 && world.engine.calls.contains("play") }
        #expect(den.heldResponseCount == 0)
        #expect(world.engine.loadedAssets.last?.startTime == nil)
    }

    @Test("Try Again after a Play from Beginning whose details failed to load starts from the beginning")
    func retryAfterDetailFailure() async throws {
        let den = den()
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        den.goOffline()
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: try await world.session(on: den), fromBeginning: true)
        let player = try await world.openPlayerToItsError()

        den.comeBackOnline()
        await player.retry()

        try await world.until { world.engines.count == 1 && world.engine.calls.contains("play") }
        #expect(world.engine.loadedAssets.last?.startTime == nil)
    }
}
