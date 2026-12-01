// No end reaches: a settled query landing while the search is still reading which servers it asks, a window of a few actor hops no fixture can hold open. The case runs the query through `retry()` before `run()` has read them.
import ParallaxJellyfinTestSupport
@testable import ParallaxFeatures
import Testing

@MainActor
@Suite("A search before its servers are known", .timeLimit(.minutes(1)))
struct SearchBeforeSourcesTests {
    @Test("a query that runs before the servers are known shows the skeleton, and the matches follow once they are")
    func queryBeforeTheServersAreKnownDoesNotReportNoResults() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
            .library("Films").movie("The Thing", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let search = JellyfinSearchViewModel(app: world.app)

        search.query = "the"
        await search.retry()
        #expect(search.state == .loading)

        world.mount { await search.run() }

        try await world.until {
            guard case .loaded(let results) = search.state else { return false }
            return results.movies.map(\.item.displayTitle) == ["The Thing"] && results.series.isEmpty
        }
    }
}
