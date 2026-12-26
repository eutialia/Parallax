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
        #expect(detail.phase == .loading)

        den.holdResponses()
        let load = Task { await detail.appeared() }
        try await world.until { den.heldResponseCount > 0 }
        #expect(detail.phase == .loading)

        den.releaseResponses()
        await load.value
        #expect(detail.phase.title == "Arrival")
    }

    @Test("a series page holds its placeholder from the moment it opens until the server answers, then shows the series")
    func seriesPlaceholder() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [1])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        #expect(detail.phase == .loading)

        den.holdResponses()
        let load = Task { await detail.appeared() }
        try await world.until { den.heldResponseCount > 0 }
        #expect(detail.phase == .loading)

        den.releaseResponses()
        await load.value
        #expect(detail.phase.title == "Severance")
    }

    @Test("a movie or series page that couldn't reach its server says so under its own title, and goes back to its placeholder and loads by itself when the network returns")
    func failedPagesSayWhyAndRecover() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Arrival", in: "Films").series("Severance", in: "Shows", episodes: [1])
        den.goOffline()
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.goOffline()
        let session = try await world.session(on: den)
        let movie = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Arrival")), on: session)
        let series = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: session)
        await movie.appeared()
        await series.appeared()

        let reason = "Couldn’t find your server. Check the URL, or make sure it’s online."
        #expect(movie.phase == .failed(title: "Couldn’t Load This Title", message: reason))
        #expect(series.phase == .failed(title: "Couldn’t Load This Series", message: reason))

        den.comeBackOnline()
        den.holdResponses()
        try await world.comeOnline()
        try await world.until { movie.phase == .loading && series.phase == .loading }
        den.releaseResponses()

        try await world.until { movie.phase.title == "Arrival" && series.phase.title == "Severance" }
    }
}

extension DetailPhase {
    var header: DetailHeader? { if case .loaded(let header) = self { header } else { nil } }
    var title: String? { header.map { HeroText(item: $0.item, regularWidth: false).title } }
}
