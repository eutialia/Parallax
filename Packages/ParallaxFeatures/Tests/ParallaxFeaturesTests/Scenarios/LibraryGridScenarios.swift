import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Library grid", .timeLimit(.minutes(1)))
struct LibraryGridScenarios {
    @Test("a library with nothing in it says so, without blaming a genre nobody picked")
    func emptyLibrary() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        #expect(grid.phase == .placeholder)

        await grid.load()

        #expect(grid.phase == .empty(title: "No Items", message: "There’s nothing in Films yet."))
    }

    @Test("each tile in a library is its own poster, the title left to VoiceOver, and one with no poster writes its title on the tile")
    func tilesArePosters() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Andor", in: "Shows", episodes: [2]).series("Bluey", in: "Shows", episodes: [2])
            .artwork("Andor").artwork("Season 1")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Shows", on: den)
        await grid.load()

        #expect(Set(grid.items.map(\.gridText.accessibilityLabel)) == ["Andor", "Bluey"])
        #expect(grid.items.allSatisfy { !$0.gridText.showsTitleUnderArt })
        let written = Dictionary(uniqueKeysWithValues: grid.items.map { ($0.displayTitle, $0.gridText.footer?.caption) })
        #expect(written == ["Andor": nil, "Bluey": "Bluey"])
        let posters = Dictionary(uniqueKeysWithValues: grid.items.map { ($0.displayTitle, $0.gridImageRef?.itemID) })
        #expect(posters == ["Andor": ItemID(rawValue: den.itemID(of: "Andor")), "Bluey": nil])
    }

    @Test("the sort menu shows the default order and cannot be used until the library opens, then names its fields and says and draws each direction as what it means for the field picked")
    func sortMenuWords() async throws {
        #expect(!LibrarySortMenu.placeholder.isEnabled)
        #expect(LibrarySortMenu.placeholder.fieldTitle == "Release Date")
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        await grid.load()

        #expect([LibrarySortMenu.title, LibrarySortMenu.fieldPickerTitle, LibrarySortMenu.directionPickerTitle] == ["Sort", "Sort By", "Order"])
        #expect(grid.sortMenu.isEnabled)
        #expect(grid.sortMenu.fields.map(\.title) == ["Release Date", "Date Added", "Title", "Rating", "Parental Rating"])
        #expect(grid.sortMenu.field == .releaseDate)
        #expect(grid.sortMenu.directions.map(\.title) == ["Newest", "Oldest"])
        #expect(grid.sortMenu.directions.map(\.systemImage) == ["clock", "clock.arrow.circlepath"])
        #expect(grid.sortMenu.directions.map(\.value) == [.descending, .ascending])
        #expect(grid.sortMenu.direction == .descending)

        grid.sortField = .title
        #expect(grid.sortMenu.directions.map(\.title) == ["A to Z", "Z to A"])
        #expect(grid.sortMenu.directions.map(\.systemImage) == ["a.square", "z.square"])
        #expect(grid.sortMenu.directions.map(\.value) == [.ascending, .descending])
        #expect(grid.sortMenu.direction == .ascending)
        grid.sortField = .communityRating
        #expect(grid.sortMenu.directions.map(\.title) == ["Highest", "Lowest"])
        #expect(grid.sortMenu.directions.map(\.systemImage) == ["star.fill", "star"])
        #expect(grid.sortMenu.direction == .descending)
        grid.sortField = .officialRating
        #expect(grid.sortMenu.directions.map(\.systemImage) == ["arrow.up", "arrow.down"])
    }

    @Test("Apple TV holds the genre chip open while the genres load, shows it once they come back, and drops it for a library with none")
    func genreSlot() async throws {
        #expect(GenreMenu.placeholder.slot == .loading)
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shorts")
            .movie("Heat", in: "Films", genres: ["Crime"]).movie("Clip", in: "Shorts")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let films = try await world.openLibrary("Films", on: den)
        let shorts = try await world.openLibrary("Shorts", on: den)
        den.holdResponses()
        let loading = Task { await films.load() }
        try await world.until { films.genreMenu.slot == .loading }
        #expect(!films.genreMenu.isOffered)

        den.releaseResponses()
        await loading.value
        try await world.until { films.genreMenu.slot == .menu }
        #expect(films.genreMenu.isOffered)
        #expect(!films.genreMenu.isFiltering)
        films.selectedGenre = "Crime"
        #expect(films.genreMenu.isFiltering)

        await shorts.load()
        try await world.until { shorts.genreMenu.slot == .none }
        #expect(!shorts.genreMenu.isOffered)
    }

    @Test("the genre menu tells VoiceOver All Genres until a genre is picked, then names and checks the genre, and All Genres clears it")
    func genreMenuReadsItsFilter() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", genres: ["Crime"]).movie("Shane", in: "Films", genres: ["Western"])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        await grid.load()
        try await world.until { grid.genreMenu.genres == ["Crime", "Western"] }
        #expect([GenreMenu.combinedTitle, GenreMenu.label, GenreMenu.clearTitle] == ["Sort and Genre", "Genre", "All Genres"])
        #expect(grid.genreMenu.title == "Genre")
        #expect(grid.genreMenu.selected == nil)
        #expect(grid.genreMenu.accessibilityValue == "All Genres")

        grid.selectedGenre = "Western"

        #expect(grid.genreMenu.title == "Western")
        #expect(grid.genreMenu.selected == "Western")
        #expect(grid.genreMenu.accessibilityValue == "Western")

        grid.selectedGenre = nil

        #expect(grid.genreMenu.selected == nil)
        #expect(grid.genreMenu.accessibilityValue == "All Genres")
    }

    @Test("a genre whose last title left the server empties the grid, says the genre matched nothing, and leaves the controls to clear it")
    func genreThatMatchesNothing() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", genres: ["Crime"]).movie("Shane", in: "Films", genres: ["Western"])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        await grid.load()
        try await world.until { grid.availableGenres == ["Crime", "Western"] }
        den.remove("Shane")

        grid.selectedGenre = "Western"
        try await world.until { grid.items.isEmpty && !grid.isRefreshing }

        #expect(grid.phase == .empty(title: "No Items", message: "Nothing in Films matches the current genre."))
        #expect(grid.showsControls)
        grid.selectedGenre = nil
        try await world.until { grid.items.map(\.displayTitle) == ["Heat"] }
    }

    @Test("a library that can't be reached says which one, and comes back by itself when the network does")
    func unreachableLibrary() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        den.goOffline()
        try await world.goOffline()

        await grid.load()
        #expect(grid.phase == .failed(title: "Couldn’t Load Films", message: "Couldn’t find your server. Check the URL, or make sure it’s online."))
        #expect(!grid.showsControls)

        den.comeBackOnline()
        try await world.comeOnline()
        try await world.until { grid.items.map(\.displayTitle) == ["Heat"] }
        #expect(grid.phase == .grid(awaitingFirstPage: false))
    }

    @Test("a sort picked while the library's first page is still loading settles the grid on that sort, with its genres")
    func sortPickedDuringTheFirstLoad() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", year: 1995, genres: ["Crime"]).movie("Arrival", in: "Films", year: 2016, genres: ["Drama"])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        den.holdResponses()

        grid.sortField = .title
        try await world.until { den.heldResponseCount == 1 }
        let opened = Task { await grid.load() }
        try await world.until { den.heldResponseCount == 2 }
        #expect(grid.phase == .placeholder)
        den.releaseResponses()
        await opened.value

        // The titles and the genres are two requests, and either can come back first.
        try await world.until {
            grid.items.map(\.displayTitle) == ["Arrival", "Heat"] && grid.availableGenres == ["Crime", "Drama"]
        }
        #expect(grid.phase == .grid(awaitingFirstPage: false))
    }

    @Test("picking the sort, direction or genre already in force asks the server for nothing")
    func repickingTheCurrentChoiceRefetchesNothing() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", genres: ["Crime"])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        await grid.load()
        try await world.until { grid.availableGenres == ["Crime"] }
        den.holdResponses()

        grid.sortField = grid.sortField
        grid.sortDirection = grid.sortDirection
        grid.selectedGenre = nil
        await mainActorCatchesUp()
        #expect(!grid.isRefreshing)
        #expect(den.heldResponseCount == 0)

        grid.sortField = .title
        await mainActorCatchesUp()
        #expect(grid.isRefreshing)
        den.releaseResponses()
        try await world.until { !grid.isRefreshing }
    }

    /// Returns once every job the main actor had queued has run: it runs them in the order they came.
    private func mainActorCatchesUp() async {
        await Task {}.value
    }

    @Test("a re-sort that fails over a loaded grid keeps its titles under a banner, and the network returning leaves the banner's Try again to the user")
    func failedResortKeepsTheGrid() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Heat", in: "Films", year: 1995).movie("Arrival", in: "Films", year: 2016)
            .series("Severance", in: "Shows", episodes: [1])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let films = try await world.openLibrary("Films", on: den)
        let shows = try await world.openLibrary("Shows", on: den)
        await films.load()
        den.goOffline()
        try await world.goOffline()
        await shows.load()

        films.sortField = .title
        try await world.until { films.refreshErrorMessage != nil }
        #expect(films.items.map(\.displayTitle) == ["Arrival", "Heat"])
        #expect(films.phase == .grid(awaitingFirstPage: false))

        den.comeBackOnline()
        try await world.comeOnline()
        try await world.until { shows.items.map(\.displayTitle) == ["Severance"] }
        #expect(films.refreshErrorMessage != nil)

        await films.retryRefresh()
        #expect(films.refreshErrorMessage == nil)
        #expect(films.items.map(\.displayTitle) == ["Arrival", "Heat"])
    }

    @Test("marking a title watched while a re-sort is loading keeps its check when the re-sort fails")
    func watchedDuringAFailedResort() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        await grid.load()
        den.holdResponses(to: .libraryPages)
        grid.sortField = .title
        try await world.until { den.heldResponseCount == 1 }

        await world.app.perform(.togglePlayed(ItemID(rawValue: den.itemID(of: "Heat")), played: false), on: try await world.session(on: den))
        try await world.until { grid.items.first?.userData.played == true }
        den.timeOutHeldResponses()
        try await world.until { grid.refreshErrorMessage != nil }

        #expect(grid.items.first?.userData.played == true)
    }

    @Test("while a re-sort loads and after it fails, scrolling to the end adds nothing, the error stays up, and Try Again lists every title once in the new order")
    func pagingWaitsForTheResort() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let titles = (1 ... 60).map { "Movie \($0 + 100)" }
        for (year, title) in titles.enumerated() { den.movie(title, in: "Films", year: 1900 + year) }
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        await grid.load()
        let newestFirst = Array(titles.reversed().prefix(50))
        #expect(grid.items.map(\.displayTitle) == newestFirst)
        den.holdResponses(to: .libraryPages)
        grid.sortField = .title
        try await world.until { den.heldResponseCount == 1 }
        let scrolled = Task { await grid.tileAppeared(try #require(grid.items.last)) }
        await mainActorCatchesUp()
        #expect(!grid.isLoadingMore)
        den.timeOutHeldResponses()
        try await scrolled.value
        try await world.until { grid.refreshErrorMessage != nil }
        den.releaseResponses()

        await grid.tileAppeared(try #require(grid.items.last))
        #expect(grid.items.map(\.displayTitle) == newestFirst)
        #expect(grid.refreshErrorMessage != nil)

        await grid.retryRefresh()
        await grid.tileAppeared(try #require(grid.items.last))
        #expect(grid.items.map(\.displayTitle) == titles)
        #expect(grid.refreshErrorMessage == nil)
    }

    @Test("genres that failed to load come back with the next sort, or by themselves when the network does, and are not asked for again after that")
    func failedGenresComeBack() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", genres: ["Crime"])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let sorted = try await world.openLibrary("Films", on: den)
        let left = try await world.openLibrary("Films", on: den)
        den.fail(.genres, status: 500)
        for grid in [sorted, left] {
            await grid.load()
            try await world.until { grid.genreMenu.slot == .none }
            #expect(grid.items.map(\.displayTitle) == ["Heat"])
        }
        den.stopFailing()

        sorted.sortField = .title
        try await world.until { sorted.genreMenu.genres == ["Crime"] && !sorted.isRefreshing }
        #expect(left.genreMenu.genres.isEmpty)

        // The genre menu's requests, then the title pages'.
        let asked = { [den.requests.count { $0.path == "/Genres" }, den.requests.count { !$0.values("startIndex").isEmpty }] }
        let before = asked()
        try await world.goOffline()
        try await world.comeOnline()
        try await world.until { left.genreMenu.genres == ["Crime"] }
        #expect(asked() == [before[0] + 1, before[1]])

        left.sortField = .title
        // `isRefreshing` first: the request count alone wakes no observation.
        try await world.until { !left.isRefreshing && asked()[1] > before[1] }
        #expect(asked() == [before[0] + 1, before[1] + 1])
    }

    @Test("favoriting a title from its page fills the heart on its tile in the library, and keeps the tile's progress")
    func favoritingUpdatesTheTile() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170).watch("Heat", minutes: 40)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let grid = try await world.openLibrary("Films", on: den)
        await grid.load()
        let heat = try #require(grid.items.first)
        let detail = await world.app.movieDetail(heat.id, on: session)
        await detail.appeared()

        await detail.toggleFavorite()

        try await world.until { grid.items.first?.userData.isFavorite == true }
        #expect(grid.items.first?.userData.playbackPositionTicks == heat.userData.playbackPositionTicks)
    }
}
