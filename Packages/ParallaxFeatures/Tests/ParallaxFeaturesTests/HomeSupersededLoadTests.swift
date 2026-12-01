// No end reaches: a source change's cancelled Home pass ending after the pass that replaced it started. The cancellation reaches URLSession on its own thread, so which ends first is a race no fixture wins; the case runs both passes through `load()` and ends the older one by hand.
import ParallaxJellyfinTestSupport
@testable import ParallaxFeatures
import Testing

@MainActor
@Suite("A superseded Home load", .timeLimit(.minutes(1)))
struct HomeSupersededLoadTests {
    @Test("a superseded Home load that ends while the newer one is still out leaves Home loading")
    func supersededLoadEndingLateKeepsHomeLoading() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let home = try #require(world.app.home)

        den.holdResponses()
        let superseded = Task { await home.load() }
        try await world.until { den.heldResponseCount == 5 }
        let current = Task { await home.load() }
        try await world.until { den.heldResponseCount == 10 }
        superseded.cancel()
        await superseded.value

        #expect(home.state == .loading)

        den.releaseResponses()
        await current.value
        #expect(home.state == .loaded)
    }
}
