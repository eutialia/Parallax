import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Search", .timeLimit(.minutes(1)))
struct SearchScenarios {
    @Test("typing a query shows nothing until the typing settles, then the matches")
    func resultsArriveAfterTheDebounce() async throws {
        let (world, search, _) = try await openSearch()

        search.query = "the"
        try await world.clock.waitForSleep(dueIn: .milliseconds(350))
        #expect(search.state == .idle)
        world.clock.advance(by: .milliseconds(350))

        try await world.until { titles(search) == Titles(movies: ["The Thing"], series: ["The Bear"]) }
    }

    /// The field fires on every keystroke; the server hears the query once typing pauses, and a
    /// pause longer than the debounce lets each settled query through.
    @Test("keystrokes closer together than the debounce search once, for the last, and a query typed after a pause searches again")
    func aBurstSearchesOnce() async throws {
        let (world, search, den) = try await openSearch()
        // A query that has come back means the servers are known, so none arrives mid-burst and
        // re-runs the query on screen at once.
        search.query = "heat"
        try await world.settleTyping()
        try await world.until { titles(search) == Titles(movies: ["Heat"], series: []) }
        let warm = den.searchTerms.count

        for query in ["t", "th"] {
            search.query = query
            try await world.clock.waitForSleep(dueIn: .milliseconds(350))
            world.clock.advance(by: .milliseconds(200))
        }
        search.query = "the"
        try await world.settleTyping()
        try await world.until { titles(search) == Titles(movies: ["The Thing"], series: ["The Bear"]) }
        #expect(Set(den.searchTerms.dropFirst(warm)) == ["the"])

        search.query = "heat"
        try await world.settleTyping()
        try await world.until { titles(search) == Titles(movies: ["Heat"], series: []) }
        #expect(den.searchTerms.dropFirst(warm).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } } == ["the", "heat"])
    }

    @Test("the search screen prompts before a query, holds the skeleton while the first answer is out, says when nothing matched, and names a failure")
    func screenCopy() async throws {
        let (world, search, den) = try await openSearch()
        #expect(search.screen == .prompt(title: "Find something to watch", message: "Movies, shows, and episodes from your library."))

        den.holdResponses(to: .search)
        search.query = "the"
        try await world.settleTyping()
        try await world.until { search.screen == .loading }
        den.releaseResponses()
        try await world.until { if case .results = search.screen { true } else { false } }

        search.query = "zzz"
        try await world.settleTyping()
        try await world.until { search.screen == .noResults }

        den.goOffline()
        search.query = "the"
        try await world.settleTyping()
        try await world.until { search.screen == .failed(title: "Couldn't search your library", message: "Parallax couldn't reach your servers.") }
    }

    @Test("refining a query over results on screen shows the refine indicator until the new matches land")
    func refiningShowsTheIndicator() async throws {
        let (world, search, den) = try await openSearch()
        search.query = "the"
        try await world.settleTyping()
        try await world.until { titles(search) == Titles(movies: ["The Thing"], series: ["The Bear"]) }
        #expect(!search.showsRefiningIndicator)

        den.holdResponses()
        search.query = "heat"
        try await world.settleTyping()
        try await world.until { search.showsRefiningIndicator }

        den.releaseResponses()
        try await world.until { titles(search) == Titles(movies: ["Heat"], series: []) && !search.showsRefiningIndicator }
    }

    @Test("narrowing the scope to Movies keeps only the movies")
    func scopeFiltersResults() async throws {
        let (world, search, _) = try await openSearch()
        search.query = "the"
        try await world.settleTyping()
        try await world.until { titles(search) == Titles(movies: ["The Thing"], series: ["The Bear"]) }

        search.scope = .movies
        try await world.settleTyping()

        try await world.until { titles(search) == Titles(movies: ["The Thing"], series: []) }
    }

    @Test("clearing the field ends the search session and puts the scope back to All")
    func clearingResetsTheScope() async throws {
        let (world, search, _) = try await openSearch()
        search.query = "the"
        try await world.settleTyping()
        try await world.until { titles(search) == Titles(movies: ["The Thing"], series: ["The Bear"]) }
        search.scope = .series
        try await world.settleTyping()
        try await world.until { titles(search) == Titles(movies: [], series: ["The Bear"]) }

        search.query = ""
        try await world.settleTyping()

        try await world.until { !search.hasActiveSearch }
        #expect(search.scope == .all)
    }

    @Test("signing into a second server mid-search puts the scope back to All and searches both servers")
    func newServerResetsTheScope() async throws {
        let (world, search, _) = try await openSearch()
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("The Fly", in: "Movies")
        search.query = "the"
        try await world.settleTyping()
        try await world.until { titles(search) == Titles(movies: ["The Thing"], series: ["The Bear"]) }
        search.scope = .movies
        try await world.settleTyping()
        try await world.until { titles(search) == Titles(movies: ["The Thing"], series: []) }

        try await world.app.signIn(server: attic.url, username: "bo", password: "")
        try await world.until { search.scope == .all }
        try await world.settleTyping()

        try await world.until { titles(search) == Titles(movies: ["The Thing", "The Fly"], series: ["The Bear"]) }
    }

    /// Typed queries run one at a time, but a source change re-runs the query on screen at once,
    /// beside a typed one still waiting on its servers.
    @Test("a search still waiting on a server signed out meanwhile never replaces the newer answer with its own")
    func signedOutServersLateAnswerIsDropped() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("Heat 2", in: "Movies")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        try await world.openHome()
        let search = JellyfinSearchViewModel(app: world.app)
        world.mount { await search.run() }
        search.query = "heat"
        try await world.settleTyping()
        try await world.until { titles(search) == Titles(movies: ["Heat", "Heat 2"], series: []) }
        // The query on screen can run more than once while the servers land; count its kinds, not its runs.
        let requestsPerQuery = Set(den.requests.filter { $0.values("searchTerm") == ["heat"] }.map { $0.values("includeItemTypes") }).count
        attic.holdResponses(to: .search)
        search.query = "hea"
        try await world.settleTyping()
        try await world.until { () async in den.searchTerms.count { $0 == "hea" } >= requestsPerQuery }
        den.movie("Heath", in: "Films")

        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()
        _ = await settings.signOut(try #require(settings.sessions.first { $0.id.rawValue == attic.id }))
        try await world.until { titles(search) == Titles(movies: ["Heat", "Heath"], series: []) && !search.showsRefiningIndicator }
        den.holdResponses(to: .search)
        search.query = "he"
        try await world.settleTyping()
        attic.releaseResponses()
        // The typed query starts only once the one Attic held has returned.
        try await world.until { search.showsRefiningIndicator }

        #expect(titles(search) == Titles(movies: ["Heat", "Heath"], series: []))
        den.releaseResponses()
    }

    @Test("a search the server can't answer fails, and shows the matches by itself once the network is back")
    func failedSearchRecovers() async throws {
        let (world, search, den) = try await openSearch()
        den.goOffline()

        search.query = "the"
        try await world.settleTyping()

        try await world.until { search.isStalled }
        #expect(search.state == .failed("Parallax couldn't reach your servers."))

        den.comeBackOnline()
        try await world.goOffline()
        try await world.comeOnline()

        try await world.until { titles(search) == Titles(movies: ["The Thing"], series: ["The Bear"]) }
    }

    @Test("results are listed as Shows, Movies and Episodes with their counts, posters named by title, each episode with its show and time under it, and each tile with its own art and server")
    func resultSections() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Bear Island", in: "Films").series("The Bear", in: "Shows", episodes: [2])
            .watch("The Bear S1E2", minutes: 20)
            .artwork("Bear Island").artwork("The Bear").artwork("The Bear S1E2")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("Bear Creek", in: "Movies")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        let search = JellyfinSearchViewModel(app: world.app)
        world.mount { await search.run() }
        #expect(SearchScopeOption.groupLabel == "Search scope")
        #expect(SearchScopeOption.all.map(\.title) == ["All", "Movies", "Shows", "Episodes"])
        #expect(SearchScopeOption.all.map(\.scope) == [.all, .movies, .series, .episodes])
        #expect(JellyfinSearchViewModel.fieldPrompt == "Search your library")

        search.query = "bear"
        try await world.settleTyping()
        try await world.until {
            if case .results(let results) = search.screen { results.movies.count == 2 } else { false }
        }
        guard case .results(let results) = search.screen else { return }
        let sections = results.sections

        #expect(sections.map(\.kind) == [.shows, .movies, .episodes])
        #expect(sections.map(\.heading.title) == ["Shows", "Movies", "Episodes"])
        #expect(sections.map(\.heading.accessibilityLabel) == ["Shows, 1 result", "Movies, 2 results", "Episodes, 2 results"])
        #expect(sections.map(\.heading.count) == [1, 2, 2])
        let tiles = Dictionary(uniqueKeysWithValues: sections.flatMap(\.tiles).map { ($0.text.title, $0) })
        #expect(tiles.mapValues(\.text.accessibilityLabel) == [
            "The Bear": "The Bear", "Bear Island": "Bear Island", "Bear Creek": "Bear Creek",
            "The Bear S1E1": "The Bear S1E1, S1 · E1 · The Bear, 50 min", "The Bear S1E2": "The Bear S1E2, S1 · E2 · The Bear, 30 min left",
        ])
        #expect(tiles.mapValues(\.text.showsTitleUnderArt) == [
            "The Bear": false, "Bear Island": false, "Bear Creek": false, "The Bear S1E1": true, "The Bear S1E2": true,
        ])
        #expect(tiles.mapValues { $0.result.jellyfinSession?.serverName } == [
            "The Bear": "Den", "Bear Island": "Den", "Bear Creek": "Attic", "The Bear S1E1": "Den", "The Bear S1E2": "Den",
        ])
        #expect(tiles.mapValues { $0.artwork?.itemID == $0.result.item.id } == [
            "The Bear": true, "Bear Island": true, "Bear Creek": false, "The Bear S1E1": false, "The Bear S1E2": true,
        ])

        search.scope = try #require(SearchScopeOption.all.first { $0.title == "Shows" }).scope
        try await world.settleTyping()
        try await world.until {
            if case .results(let narrowed) = search.screen { narrowed.sections.map(\.kind) == [.shows] } else { false }
        }
    }

    private func openSearch() async throws -> (AppWorld, JellyfinSearchViewModel, FakeJellyfinServer) {
        let den = FakeJellyfinServer(name: "Den").user("ana")
            .library("Films").library("Shows", of: .shows)
            .movie("The Thing", in: "Films").movie("Heat", in: "Films")
            .series("The Bear", in: "Shows", episodes: [])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let search = JellyfinSearchViewModel(app: world.app)
        world.mount { await search.run() }
        return (world, search, den)
    }

    private struct Titles: Equatable {
        let movies: [String]
        let series: [String]
    }

    private func titles(_ search: JellyfinSearchViewModel) -> Titles? {
        guard case .loaded(let results) = search.state else { return nil }
        return Titles(movies: results.movies.map(\.item.displayTitle), series: results.series.map(\.item.displayTitle))
    }
}

private extension AppWorld {
    /// The user stops typing: the debounce runs out.
    func settleTyping() async throws {
        try await clock.waitForSleep(dueIn: .milliseconds(350))
        clock.advance(by: .milliseconds(350))
    }
}
