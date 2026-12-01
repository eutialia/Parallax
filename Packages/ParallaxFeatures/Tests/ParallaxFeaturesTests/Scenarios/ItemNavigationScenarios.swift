import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// Which detail page a tile's tap or long-press menu pushes, and on which server.
@MainActor
@Suite("Opening a detail page", .timeLimit(.minutes(1)))
struct ItemNavigationScenarios {
    @Test("a library's movie and series tiles open their own pages, on the tile's server")
    func libraryTilesOpenTheirPages() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Arrival", in: "Films").series("Severance", in: "Shows", episodes: [2])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let films = try await world.openLibrary("Films", on: den)
        let shows = try await world.openLibrary("Shows", on: den)
        await films.load()
        await shows.load()
        let arrival = try #require(films.items.first)
        let severance = try #require(shows.items.first)

        let movieTap = MediaTileTap.resolve(arrival, on: session, moviePlays: false)
        let seriesTap = MediaTileTap.resolve(severance, on: session, moviePlays: false)

        #expect(movieTap == .openDetail(.movie(arrival.id, .jellyfin(session))))
        #expect(seriesTap == .openDetail(.series(severance.id, .jellyfin(session))))
        guard case .openDetail(let toMovie) = movieTap, case .openDetail(let toSeries) = seriesTap else { return }
        #expect(await world.titleOfPage(toMovie) == "Arrival")
        #expect(await world.titleOfPage(toSeries) == "Severance")
    }

    @Test("on Home, a movie card's View Details opens the movie and an episode card's Go to Series opens its series, on the card's server")
    func homeMenusOpenTheirPages() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Heat", in: "Films").series("Severance", in: "Shows", episodes: [3])
            .watch("Heat", minutes: 40).watch("Severance S1E2", minutes: 10)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        try await world.openHome()
        let cards = try #require(world.app.home?.continueWatching)
        let heat = try #require(cards.first { $0.item.displayTitle == "Heat" })
        let episode = try #require(cards.first { $0.item.displayTitle == "Severance S1E2" })
        let context = MediaTileMenuContext(moviePlaysOnTap: true)

        let viewDetails = MediaTileMenuAction.menu(for: heat.item, on: session, context: context).first
        let goToSeries = MediaTileMenuAction.menu(for: episode.item, on: session, context: context).first

        let severanceID = ItemID(rawValue: den.itemID(of: "Severance"))
        #expect(viewDetails == .viewDetails(.movie(heat.item.id, .jellyfin(session))))
        #expect(goToSeries == .goToSeries(.series(severanceID, .jellyfin(session))))
        guard case .viewDetails(let toMovie) = viewDetails, case .goToSeries(let toSeries) = goToSeries else { return }
        #expect(await world.titleOfPage(toMovie) == "Heat")
        #expect(await world.titleOfPage(toSeries) == "Severance")
    }
}

private extension AppWorld {
    /// The title the page `navigation` pushes shows once loaded, as the navigation stack's
    /// destination opens it.
    func titleOfPage(_ navigation: ItemNavigation) async -> String? {
        switch navigation {
        case .movie(let id, .jellyfin(let session)):
            let page = await app.movieDetail(id, on: session)
            await page.load()
            guard case .loaded(let detail) = page.state else { return nil }
            return detail.movie.title
        case .series(let id, .jellyfin(let session)):
            let page = await app.seriesDetail(id, on: session)
            await page.load()
            guard case .loaded(let detail, _) = page.state else { return nil }
            return detail.series.title
        case .movie(_, .fileServer), .series(_, .fileServer):
            return nil
        }
    }
}
