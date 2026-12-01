import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// What a detail page shows before, while and after it asks its server for the title.
@MainActor
@Suite("Detail loading", .timeLimit(.minutes(1)))
struct DetailLoadScenarios {
    @Test("a movie page holds its placeholder from the moment it opens until the server answers, then shows the movie")
    func moviePlaceholderThenMovie() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Arrival", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Arrival")), on: try await world.session(on: den))
        #expect(detail.state == .idle)

        den.holdResponses()
        let load = Task { await detail.load() }
        try await world.until { den.heldResponseCount > 0 }
        #expect(detail.state == .loading)

        den.releaseResponses()
        await load.value
        guard case .loaded(let shown) = detail.state else {
            Issue.record("the movie page never showed the movie")
            return
        }
        #expect(shown.movie.title == "Arrival")
    }

    @Test("a series page holds its placeholder from the moment it opens until the server answers, then shows the series")
    func seriesPlaceholder() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [1])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        #expect(detail.state == .idle)

        den.holdResponses()
        let load = Task { await detail.load() }
        try await world.until { den.heldResponseCount > 0 }
        #expect(detail.state == .loading)

        den.releaseResponses()
        await load.value
        guard case .loaded(let shown, _) = detail.state else {
            Issue.record("the series page never showed the series")
            return
        }
        #expect(shown.series.title == "Severance")
    }

    @Test("a movie or series page that couldn't reach its server says so under its own title, and loads by itself when the network returns")
    func failedPagesSayWhyAndRecover() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Arrival", in: "Films").series("Severance", in: "Shows", episodes: [1])
        den.goOffline()
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.goOffline()
        let session = try await world.session(on: den)
        let movie = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Arrival")), on: session)
        let series = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: session)
        await movie.load()
        await series.load()

        #expect(movie.state == .failed("Couldn't find your server. Check the URL, or make sure it's online."))
        #expect(movie.failureTitle == "Couldn't load this title")
        #expect(series.state == .failed("Couldn't find your server. Check the URL, or make sure it's online."))
        #expect(series.failureTitle == "Couldn't load this series")

        den.comeBackOnline()
        try await world.comeOnline()

        try await world.until {
            if case .loaded = movie.state, case .loaded = series.state { true } else { false }
        }
        guard case .loaded(let shown) = movie.state, case .loaded(let page, _) = series.state else {
            Issue.record("a recovered page never showed its title")
            return
        }
        #expect([shown.movie.title, page.series.title] == ["Arrival", "Severance"])
    }
}
