import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Favorites", .timeLimit(.minutes(1)))
struct FavoritesScenarios {
    @Test("favorites from two servers show as one section per server, each titled by its server, in its server's order, and drawn from it, each tile its own poster titled for VoiceOver")
    func sectionPerServer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", year: 1995).movie("Arrival", in: "Films", year: 2016).movie("Ronin", in: "Films")
            .favorite("Heat").favorite("Arrival").artwork("Heat")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies")
            .movie("Alien", in: "Movies").favorite("Alien")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        let favorites = FavoritesViewModel()

        world.mount { await favorites.run(in: world.app) }

        try await world.until {
            favorites.visibleSections.map { $0.grid.items.map(\.displayTitle) } == [["Arrival", "Heat"], ["Alien"]]
        }
        #expect(favorites.visibleSections.map(\.title) == ["Den", "Attic"])
        #expect(favorites.visibleSections.map(\.heading.title) == ["Den", "Attic"])
        #expect(favorites.visibleSections.map(\.session.serverURL) == [den.url, attic.url])
        let denTiles = favorites.visibleSections[0].grid.items
        #expect(denTiles.map(\.gridText.accessibilityLabel) == ["Arrival", "Heat"])
        #expect(denTiles.allSatisfy { !$0.gridText.showsTitleUnderArt })
        #expect(denTiles.map { $0.gridImageRef?.itemID } == [nil, ItemID(rawValue: den.itemID(of: "Heat"))])
    }

    @Test("a section of more than fifty favorites pages in the rest behind a loading row once its last tile comes on screen")
    func sectionPagesBehindALoadingRow() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        for number in 1 ... 60 {
            den.movie("Movie \(number)", in: "Films", year: 1900 + number).favorite("Movie \(number)")
        }
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { favorites.visibleSections.first?.grid.items.count == 50 }
        let section = try #require(favorites.visibleSections.first)
        #expect(!section.grid.isLoadingMore)

        let last = try #require(section.grid.items.last)
        den.holdResponses()
        let paging = Task { await section.grid.tileAppeared(last) }
        try await world.until { section.grid.isLoadingMore }
        #expect(section.grid.items.count == 50)

        den.releaseResponses()
        await paging.value
        #expect(!section.grid.isLoadingMore)
        #expect(section.grid.items.count == 60)
    }

    @Test("unfavoriting from a tile's menu removes it from Favorites and clears the heart on its page")
    func unfavoriteFromTheMenu() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", year: 1995).movie("Arrival", in: "Films", year: 2016)
            .favorite("Heat").favorite("Arrival")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { favorites.visibleSections.first?.grid.items.count == 2 }
        let heat = try #require(favorites.visibleSections.first?.grid.items.first { $0.displayTitle == "Heat" })
        let detail = await world.app.movieDetail(heat.id, on: session)
        await detail.appeared()
        #expect([detail.favoriteToggle.accessibilityLabel, detail.favoriteToggle.systemImage] == ["Remove from Favorites", "heart.fill"])
        #expect(detail.favoriteToggle.isSelected)

        let menu = MediaTileMenuAction.menu(for: heat, on: session)
        #expect(menu.map(\.title) == ["Play", "Remove from Favorites", "Mark as Watched"])
        #expect(menu.map(\.systemImage) == ["play.fill", "heart.slash", "checkmark.circle"])
        let unfavorite = try #require(menu.first {
            if case .toggleFavorite = $0 { true } else { false }
        })
        await world.app.perform(unfavorite, on: session)

        try await world.until { favorites.visibleSections.first?.grid.items.map(\.displayTitle) == ["Arrival"] }
        try await world.until { !detail.isFavorite }
        #expect(detail.favoriteToggle.accessibilityLabel == "Add to Favorites")
        #expect(!detail.favoriteToggle.isSelected)
        #expect(!den.isFavorite("Heat"))
        let reopened = FavoritesViewModel()
        world.mount { await reopened.run(in: world.app) }
        try await world.until { reopened.visibleSections.first?.grid.items.map(\.displayTitle) == ["Arrival"] }
    }

    @Test("a server that can't be reached keeps its section, uncounted and named, beside the one that loaded")
    func unreachableServerKeepsItsSection() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films").favorite("Heat")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("Alien", in: "Movies").favorite("Alien")
        let loft = FakeJellyfinServer(name: "Loft").user("cy").library("Movies").movie("Ronin", in: "Movies")
        attic.goOffline()
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo"), (loft, "cy")])
        let favorites = FavoritesViewModel()

        world.mount { await favorites.run(in: world.app) }

        try await world.until { favorites.visibleSections.count == 2 && favorites.sections.allSatisfy { $0.grid.state != .loading } }
        #expect(favorites.screen == .wall)
        #expect(favorites.showsControls)
        #expect(favorites.visibleSections.map(\.title) == ["Den", "Attic"])
        #expect(favorites.visibleSections.map(\.count) == [1, nil])
        #expect(favorites.visibleSections.map(\.failureMessage) == [nil, "Couldn’t reach Attic."])
        #expect(favorites.visibleSections.map(\.heading.accessibilityLabel) == ["Den, 1 item", "Attic"])

        attic.comeBackOnline()
        let attics = try #require(favorites.visibleSections.last)
        await attics.grid.load()
        #expect(favorites.visibleSections.map(\.count) == [1, 1])
        #expect(favorites.visibleSections.map(\.heading.accessibilityLabel) == ["Den, 1 item", "Attic, 1 item"])
    }

    @Test("with every server unreachable Favorites says so, and with no favorites anywhere it says how they get there")
    func nothingToShow() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        let favorites = FavoritesViewModel()
        #expect(favorites.screen == .placeholder)
        #expect(!favorites.sortMenu.isEnabled)

        world.mount { await favorites.run(in: world.app) }

        try await world.until { favorites.screen == .empty(title: "No Favorites", message: "Movies and shows you favorite will show up here.") }
        #expect(favorites.sortMenu.isEnabled)
        #expect(!favorites.showsControls)

        den.goOffline()
        attic.goOffline()
        let offline = FavoritesViewModel()
        world.mount { await offline.run(in: world.app) }
        try await world.until { offline.screen == .failed(title: "Couldn’t Load Favorites", message: "Parallax couldn’t reach your servers.") }
    }

    @Test("a sort or genre picked on Favorites reorders and narrows every server's section, and the genres offered are every server's")
    func sortAndGenreReachEveryServer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", year: 1995, genres: ["Crime"]).movie("Arrival", in: "Films", year: 2016, genres: ["Drama"])
            .favorite("Heat").favorite("Arrival")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies")
            .movie("Alien", in: "Movies", year: 1979, genres: ["Horror"]).movie("Brazil", in: "Movies", year: 1985, genres: ["Drama"])
            .favorite("Alien").favorite("Brazil")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { Self.titles(favorites) == [["Arrival", "Heat"], ["Brazil", "Alien"]] }
        try await world.until { favorites.genreMenu.genres == ["Crime", "Drama", "Horror"] }
        #expect(favorites.genreMenu.slot == .menu)
        #expect(favorites.genreMenu.selected == nil)

        favorites.sortDirection = .ascending
        try await world.until { Self.titles(favorites) == [["Heat", "Arrival"], ["Alien", "Brazil"]] }
        favorites.sortField = .title
        #expect(favorites.sortDirection == .ascending)
        favorites.sortField = .releaseDate
        #expect(favorites.sortDirection == .descending)
        try await world.until { Self.titles(favorites) == [["Arrival", "Heat"], ["Brazil", "Alien"]] }

        favorites.selectedGenre = "Drama"
        try await world.until { Self.titles(favorites) == [["Arrival"], ["Brazil"]] }
        #expect(favorites.genreMenu.selected == "Drama")
        #expect(favorites.genreMenu.isFiltering)
    }

    @Test("a server signed into while Favorites is sorted by title joins in title order, with its genres")
    func serverAddedLaterTakesThePickedSort() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films").favorite("Heat")
        let attic = FakeJellyfinServer(name: "Attic").user("bo", password: "pw").library("Movies")
            .movie("Brazil", in: "Movies", year: 1985, genres: ["Drama"]).movie("Alien", in: "Movies", year: 1979, genres: ["Horror"])
            .favorite("Alien").favorite("Brazil")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { Self.titles(favorites) == [["Heat"]] }
        favorites.sortField = .title
        try await world.until { favorites.sections.allSatisfy { !$0.grid.isRefreshing } }

        let login = LoginViewModel(app: world.app)
        login.serverURLInput = attic.url.absoluteString
        login.username = "bo"
        login.password = "pw"
        await login.submit()

        try await world.until { Self.titles(favorites) == [["Heat"], ["Alien", "Brazil"]] }
        try await world.until { favorites.availableGenres == ["Drama", "Horror"] }
    }

    @Test("a server signed into while a genre is picked joins with only its favorites of that genre")
    func serverAddedLaterTakesThePickedGenre() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", genres: ["Crime"]).movie("Arrival", in: "Films", genres: ["Drama"])
            .favorite("Heat").favorite("Arrival")
        let attic = FakeJellyfinServer(name: "Attic").user("bo", password: "pw").library("Movies")
            .movie("Brazil", in: "Movies", genres: ["Drama"]).movie("Alien", in: "Movies", genres: ["Horror"])
            .favorite("Alien").favorite("Brazil")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { favorites.genreMenu.genres == ["Crime", "Drama"] }
        favorites.selectedGenre = "Drama"
        try await world.until { Self.titles(favorites) == [["Arrival"]] }

        let login = LoginViewModel(app: world.app)
        login.serverURLInput = attic.url.absoluteString
        login.username = "bo"
        login.password = "pw"
        await login.submit()

        try await world.until { favorites.sections.count == 2 && favorites.sections.allSatisfy { $0.grid.state == .loaded } }
        #expect(Self.titles(favorites) == [["Arrival"], ["Brazil"]])
    }

    @Test("a title favorited elsewhere joins an open Favorites in its server's order, with its genre, also when it is the first")
    func favoritedElsewhere() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", year: 1995, genres: ["Crime"]).movie("Arrival", in: "Films", year: 2016, genres: ["Drama"])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { favorites.screen == .empty(title: "No Favorites", message: "Movies and shows you favorite will show up here.") }

        await world.app.perform(.toggleFavorite(ItemID(rawValue: den.itemID(of: "Heat")), isFavorite: false), on: try await world.session(on: den))
        try await world.until { Self.titles(favorites) == [["Heat"]] && favorites.genreMenu.genres == ["Crime"] }

        await world.app.perform(.toggleFavorite(ItemID(rawValue: den.itemID(of: "Arrival")), isFavorite: false), on: try await world.session(on: den))
        try await world.until { Self.titles(favorites) == [["Arrival", "Heat"]] && favorites.genreMenu.genres == ["Crime", "Drama"] }
    }

    @Test("unfavoriting titles of a long section leaves none of the others out when the next page loads")
    func unfavoritingKeepsThePagesWhole() async throws {
        let (world, den, grid) = try await longSection()

        // The section has not loaded Movie 101 yet.
        for title in ["Movie 101", "Movie 160", "Movie 150", "Movie 140"] {
            await world.app.perform(.toggleFavorite(ItemID(rawValue: den.itemID(of: title)), isFavorite: true), on: try await world.session(on: den))
        }
        try await world.until { grid.items.count == 47 }
        await grid.tileAppeared(try #require(grid.items.last))

        let left = (102 ... 160).reversed().filter { ![160, 150, 140].contains($0) }.map { "Movie \($0)" }
        #expect(grid.items.map(\.displayTitle) == left)
    }

    @Test("a title favorited elsewhere joins a section scrolled past its first page without cutting it short")
    func favoritingKeepsTheLength() async throws {
        let (world, den, grid) = try await longSection()
        await grid.tileAppeared(try #require(grid.items.last))
        #expect(grid.items.count == 60)

        await world.app.perform(.toggleFavorite(ItemID(rawValue: den.itemID(of: "Heat")), isFavorite: false), on: try await world.session(on: den))

        try await world.until { grid.items.contains { $0.displayTitle == "Heat" } }
        #expect(grid.items.count == 61)
    }

    /// Sixty favorites, newest first from Movie 160, with the first fifty loaded, and a film from
    /// before all of them that is not one.
    private func longSection() async throws -> (AppWorld, FakeJellyfinServer, LibraryGridViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", year: 1995)
        for number in 101 ... 160 {
            den.movie("Movie \(number)", in: "Films", year: 1900 + number).favorite("Movie \(number)")
        }
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { favorites.visibleSections.first?.grid.items.count == 50 }
        return (world, den, try #require(favorites.visibleSections.first).grid)
    }

    @Test("a genre request that fails after a favorite changes leaves the genre menu as it was")
    func failedGenresKeepTheMenu() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", genres: ["Crime"]).movie("Arrival", in: "Films", genres: ["Drama"])
            .favorite("Heat").favorite("Arrival")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { favorites.genreMenu.genres == ["Crime", "Drama"] }
        let genreRequests = { den.requests.count { $0.values("fields") == ["Genres"] } }
        let asked = genreRequests()

        den.fail(.genres, status: 500)
        await world.app.perform(.toggleFavorite(ItemID(rawValue: den.itemID(of: "Heat")), isFavorite: true), on: try await world.session(on: den))
        try await world.until { () async in genreRequests() > asked }
        // A later request's answer is handled after the failure.
        await world.app.perform(.togglePlayed(ItemID(rawValue: den.itemID(of: "Arrival")), played: false), on: try await world.session(on: den))
        try await world.until { favorites.visibleSections.first?.grid.items.first?.userData.played == true }

        #expect(Self.titles(favorites) == [["Arrival"]])
        #expect(favorites.genreMenu.genres == ["Crime", "Drama"])
    }

    @Test("the genre menu of a Favorites whose genres failed to load comes back by itself when the network does")
    func failedGenresComeBack() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", genres: ["Crime"]).favorite("Heat")
        den.fail(.genres, status: 500)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { Self.titles(favorites) == [["Heat"]] && favorites.genreMenu.slot == .none }
        den.stopFailing()

        try await world.goOffline()
        try await world.comeOnline()

        try await world.until { favorites.genreMenu.genres == ["Crime"] }
    }

    @Test("unfavoriting the last title of a genre takes the genre off the menu, and a genre still picked stays until it is cleared")
    func unfavoritingTakesItsGenre() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", genres: ["Crime"]).movie("Arrival", in: "Films", genres: ["Drama"])
            .favorite("Heat").favorite("Arrival")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { favorites.genreMenu.genres == ["Crime", "Drama"] }

        await world.app.perform(.toggleFavorite(ItemID(rawValue: den.itemID(of: "Heat")), isFavorite: true), on: try await world.session(on: den))
        try await world.until { favorites.genreMenu.genres == ["Drama"] }

        favorites.selectedGenre = "Drama"
        await world.app.perform(.toggleFavorite(ItemID(rawValue: den.itemID(of: "Arrival")), isFavorite: true), on: try await world.session(on: den))
        try await world.until { favorites.sections.allSatisfy { $0.grid.availableGenres.isEmpty } }
        #expect(favorites.genreMenu.genres == ["Drama"])

        favorites.selectedGenre = nil
        #expect(!favorites.genreMenu.isOffered)
    }

    @Test("unfavoriting a title on one server leaves the same title, with the same id, in the other server's section")
    func unfavoritingStaysOnItsServer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films").favorite("Heat")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Films").movie("Heat", in: "Films").favorite("Heat")
        #expect(den.itemID(of: "Heat") == attic.itemID(of: "Heat"))
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { Self.titles(favorites) == [["Heat"], ["Heat"]] }
        let heat = ItemID(rawValue: den.itemID(of: "Heat"))

        await world.app.perform(.toggleFavorite(heat, isFavorite: true), on: try await world.session(on: attic))
        try await world.until { Self.titles(favorites) == [["Heat"]] }
        await world.app.perform(.togglePlayed(heat, played: false), on: try await world.session(on: den))
        try await world.until { favorites.visibleSections.first?.grid.items.first?.userData.played == true }

        #expect(favorites.visibleSections.map(\.title) == ["Den"])
    }

    @Test("marking a favorite watched keeps it in Favorites, still a favorite and now watched")
    func watchedFavoriteStays() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films").favorite("Heat")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { Self.titles(favorites) == [["Heat"]] }

        await world.app.perform(.togglePlayed(ItemID(rawValue: den.itemID(of: "Heat")), played: false), on: try await world.session(on: den))

        try await world.until { favorites.visibleSections.first?.grid.items.first?.userData.played == true }
        #expect(favorites.visibleSections.first?.grid.items.first?.userData.isFavorite == true)
    }

    private static func titles(_ favorites: FavoritesViewModel) -> [[String]] {
        favorites.visibleSections.map { $0.grid.items.map(\.displayTitle) }
    }

    @Test("a genre no favorite carries says so, not that there are no favorites, and leaves the controls to clear it")
    func genreThatMatchesNoFavorite() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", genres: ["Crime"]).movie("Shane", in: "Films", genres: ["Western"])
            .favorite("Heat").favorite("Shane")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }
        try await world.until { favorites.availableGenres == ["Crime", "Western"] }
        den.remove("Shane")

        favorites.selectedGenre = "Western"

        try await world.until { favorites.screen == .empty(title: "No Favorites", message: "None of your favorites match the current genre.") }
        #expect(favorites.showsControls)
    }

    @Test("while a server is still answering, another with no favorites leaves the placeholder up instead of a blank wall")
    func placeholderWhileAServerAnswers() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("Alien", in: "Movies").favorite("Alien")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        try await world.openHome()
        attic.holdResponses()
        let favorites = FavoritesViewModel()
        world.mount { await favorites.run(in: world.app) }

        try await world.until { favorites.sections.first?.grid.state == .loaded }
        #expect(favorites.screen == .placeholder)

        attic.releaseResponses()
        try await world.until { Self.titles(favorites) == [["Alien"]] }
        #expect(favorites.screen == .wall)
    }
}
