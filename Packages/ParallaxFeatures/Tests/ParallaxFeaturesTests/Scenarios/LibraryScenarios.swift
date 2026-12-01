import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Library", .timeLimit(.minutes(1)))
struct LibraryScenarios {
    @Test("the library list shows each server's libraries under its name, and a hidden library drops out")
    func listShowsEachServersLibraries() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        try await world.openHome()
        #expect(world.sidebar == [
            AppWorld.SidebarSection(title: "Den", libraries: ["Films", "Shows"]),
            AppWorld.SidebarSection(title: "Attic", libraries: ["Movies"]),
        ])
        #expect(world.app.libraries.groups.needsPerSourceTitles)
        #expect(world.app.libraries.groups.map(\.title) == ["Den", "Attic"])

        let visibleLibraries = VisibleLibrariesModel(session: try await world.session(on: den), app: world.app)
        await visibleLibraries.load()
        let shows = try #require(visibleLibraries.rows.first { $0.title == "Shows" }).collection
        await visibleLibraries.toggle(shows)

        try await world.until {
            world.sidebar == [
                AppWorld.SidebarSection(title: "Den", libraries: ["Films"]),
                AppWorld.SidebarSection(title: "Attic", libraries: ["Movies"]),
            ]
        }
    }

    @Test("a Jellyfin card leaves its name to the server's banner art and gives it to VoiceOver, an SMB share's card writes its name, and each sidebar tab takes its library's glyph")
    func libraryCardsAndTabs() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows).library("Everything", of: .untyped)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")], savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.openHome()
        let entries = world.app.libraries.groups.allEntries

        let cards = entries.map(LibraryCardText.init)
        #expect(cards.map(\.drawnName) == [nil, nil, nil, "Media"])
        #expect(cards.map(\.accessibilityLabel) == ["Films", "Shows", "Everything", "Media"])
        #expect(cards.map(\.chipSymbol) == ["film", "tv", "rectangle.stack", "film"])
        #expect(entries.map(\.tabSymbolName) == ["film", "tv", "rectangle.stack", "externaldrive.badge.wifi"])
        #expect([LibraryCardText.favorites.drawnName, LibraryCardText.favorites.accessibilityLabel] == ["Favorites", "Favorites"])
    }

    /// Jellyfin declares no type for a mixed-content library. Read as unknown and dropped, those
    /// libraries once vanished from every list while their films and shows sat on the server.
    @Test("a library of music, music videos, books, photos, live TV or playlists stays off the list, and one that declares no type is listed and opens")
    func onlyBrowsableLibrariesAreListed() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
            .library("Films").library("Songs", of: .music).library("Clips", of: .musicVideos)
            .library("Shows", of: .shows).library("Reading", of: .books).library("Holidays", of: .photos)
            .library("Everything", of: .untyped).library("Channels", of: .liveTV).library("Mixes", of: .playlists)
            .movie("Heat", in: "Everything", year: 1995)
            .series("Severance", in: "Everything", episodes: [9])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        #expect(world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films", "Shows", "Everything"])])
        #expect(!world.app.libraries.groups.needsPerSourceTitles)

        let grid = try await world.openLibrary("Everything", on: den)
        await grid.load()
        #expect(Set(grid.items.map(\.displayTitle)) == ["Heat", "Severance"])
    }

    /// The direction menu relabels per field, so a direction carried over from the last field
    /// would change meaning: Newest becomes Z to A.
    @Test("a library opens newest first, and a picked field starts in the order its name means: titles A to Z, dates and ratings highest first")
    func pickedFieldStartsInItsOwnDirection() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", year: 1995)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        #expect(grid.sortField == .releaseDate && grid.sortDirection == .descending)

        let expected: [ItemSort.Field: ItemSort.Direction] = [
            .title: .ascending, .releaseDate: .descending, .dateAdded: .descending,
            .communityRating: .descending, .officialRating: .descending,
        ]
        #expect(Set(expected.keys) == Set(ItemSort.Field.allCases))
        for field in ItemSort.Field.allCases {
            for previous in ItemSort.Direction.allCases {
                grid.sortDirection = previous
                grid.sortField = field
                #expect(grid.sortDirection == expected[field], "\(field) after \(previous)")
            }
        }
    }

    @Test("a large library pages in fifty at a time as its last tile comes on screen, until it runs out")
    func gridPagesThroughALargeLibrary() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        for number in 1 ... 120 {
            den.movie("Movie \(number)", in: "Films", year: 1900 + number)
        }
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)

        await grid.load()
        #expect(grid.items.count == 50)
        #expect(grid.items.first?.displayTitle == "Movie 120")

        await grid.tileAppeared(try #require(grid.items.first))
        #expect(grid.items.count == 50)
        await grid.tileAppeared(try #require(grid.items.last))
        #expect(grid.items.count == 100)
        await grid.tileAppeared(try #require(grid.items.last))
        #expect(grid.items.count == 120)
        await grid.tileAppeared(try #require(grid.items.last))
        #expect(grid.items.count == 120)
        #expect(grid.items.last?.displayTitle == "Movie 1")
    }

    @Test("a field and an order picked from the sort menu reorder the grid, and a genre picked from the genre menu narrows it")
    func sortAndGenreChangeTheGrid() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", year: 1995, genres: ["Crime", "Drama"])
            .movie("Arrival", in: "Films", year: 2016, genres: ["Drama"])
            .movie("Ronin", in: "Films", year: 1998, genres: ["Action"])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        await grid.load()
        #expect(grid.items.map(\.displayTitle) == ["Arrival", "Ronin", "Heat"])
        try await world.until { grid.availableGenres == ["Action", "Crime", "Drama"] }

        grid.sortField = try #require(grid.sortMenu.fields.first { $0.title == "Title" }).value
        try await world.until { grid.items.map(\.displayTitle) == ["Arrival", "Heat", "Ronin"] }
        #expect(grid.sortMenu.field == .title)
        grid.sortDirection = try #require(grid.sortMenu.directions.first { $0.title == "Z to A" }).value
        try await world.until { grid.items.map(\.displayTitle) == ["Ronin", "Heat", "Arrival"] }

        grid.selectedGenre = try #require(grid.genreMenu.genres.first { $0 == "Drama" })
        try await world.until { grid.items.map(\.displayTitle) == ["Heat", "Arrival"] }
        #expect(grid.genreMenu.selected == "Drama")
    }

    @Test("servers that can't be reached are named above the libraries that loaded, in words that agree with how many there are", arguments: [
        ([], nil),
        (["Attic"], "Couldn't reach Attic. Its libraries are missing."),
        (["Attic", "Loft"], "Couldn't reach Attic and Loft. Their libraries are missing."),
        (["Attic", "Loft", "Barn"], "Couldn't reach 3 servers. Their libraries are missing."),
    ] as [([String], String?)])
    func unreachableServersAreNamed(offline: [String], notice: String?) async throws {
        let servers = [("Den", "ana"), ("Attic", "bo"), ("Loft", "cy"), ("Barn", "di")].map { name, user in
            (server: FakeJellyfinServer(name: name).user(user).library("\(name) Films"), user: user)
        }
        servers.filter { offline.contains($0.server.name) }.forEach { $0.server.goOffline() }
        let world = try await AppWorld.launch(signedIn: servers)
        try await world.openHome()

        #expect(world.app.libraries.screen == .list(unreachableNotice: notice))
    }

    @Test("with every server unreachable the Library tab says it couldn't reach them, and with no library anywhere it says how to add one")
    func nothingToList() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        den.goOffline()
        let offline = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await offline.openHome()
        #expect(offline.app.libraries.screen == .unreachable(
            title: "Couldn't load libraries",
            message: "Parallax couldn't reach your servers. Check your connection and try again."
        ))

        let bare = FakeJellyfinServer(name: "Bare").user("ana")
        let empty = try await AppWorld.launch(signedIn: [(bare, "ana")])
        try await empty.openHome()
        #expect(empty.app.libraries.screen == .empty(
            title: "No libraries", message: "Add a Jellyfin or SMB source in Settings to browse your library."
        ))
    }

    @Test("a Jellyfin server signed in after an SMB server still lists above it, and two libraries of one name on two servers stay apart")
    func listOrderAndSameNamedLibraries() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "pw").library("Media").movie("Heat", in: "Media")
        let attic = FakeJellyfinServer(name: "Attic").user("bo", password: "pw").library("Media").movie("Alien", in: "Media")
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        for (server, user) in [(den, "ana"), (attic, "bo")] {
            let login = LoginViewModel(app: world.app)
            login.serverURLInput = server.url.absoluteString
            login.username = user
            login.password = "pw"
            await login.submit()
        }

        try await world.until {
            world.sidebar == [
                AppWorld.SidebarSection(title: "Den", libraries: ["Media"]),
                AppWorld.SidebarSection(title: "Attic", libraries: ["Media"]),
                AppWorld.SidebarSection(title: "nas.local", libraries: ["Media"]),
            ]
        }
        #expect(world.app.libraries.groups.map(\.title) == ["Den", "Attic", "nas.local"])
        #expect(Set(world.app.libraries.groups.allEntries.map(\.id)).count == 3)
        let atticMedia = try await world.openLibrary("Media", on: attic)
        await atticMedia.load()
        #expect(atticMedia.items.map(\.displayTitle) == ["Alien"])
    }

    @Test("hiding a library on one server spares the same-named library on another, and a server with every library hidden drops its section")
    func hidingIsPerServer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        try await world.openHome()

        let atticLibraries = VisibleLibrariesModel(session: try await world.session(on: attic), app: world.app)
        await atticLibraries.load()
        await atticLibraries.toggle(try #require(atticLibraries.rows.first).collection)

        try await world.until { world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films", "Shows"])] }
        #expect(world.app.libraries.groups.map(\.source.sourceID) == [.jellyfin(ServerID(rawValue: den.id))])
    }

    @Test("an SMB server with no share picked adds no section, and an SMB-only list never reads as offline")
    func smbSections() async throws {
        let bare = SMBServerData(host: "attic.local", username: "ana", domain: "WORKGROUP", shares: [])
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2"), (bare, "hunter2")])
        try await world.goOffline()

        try await world.openHome()

        #expect(world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Media"])])
        #expect(world.app.libraries.failedSourceIDs.isEmpty)
        #expect(world.app.libraries.screen == .list(unreachableNotice: nil))
    }

    @Test("a server signed out because it revoked our token drops out of the list without reading as unreachable, and signing back in brings its libraries back")
    func signedOutServerIsNotUnreachable() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        try await world.openHome()

        attic.revokeAllTokens()
        await world.relaunch()
        try await world.until { world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films"])] }
        #expect(world.app.libraries.screen == .list(unreachableNotice: nil))

        let login = LoginViewModel(app: world.app, prefilledServerURL: attic.url.absoluteString)
        login.username = "bo"
        await login.submit()
        try await world.until {
            world.sidebar == [
                AppWorld.SidebarSection(title: "Den", libraries: ["Films"]),
                AppWorld.SidebarSection(title: "Attic", libraries: ["Movies"]),
            ]
        }
    }
}
