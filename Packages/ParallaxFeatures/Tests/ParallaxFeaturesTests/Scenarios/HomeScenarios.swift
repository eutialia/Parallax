import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Home", .timeLimit(.minutes(1)))
struct HomeScenarios {
    @Test("Continue Watching and Next Up show the server's items, most recently watched first")
    func shelvesShowTheServersItems() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
            .library("Films").library("Shows", of: .shows)
            .movie("Arrival", in: "Films").movie("Heat", in: "Films")
            .series("Severance", in: "Shows", episodes: [3]).series("Andor", in: "Shows", episodes: [2])
            .watch("Heat", minutes: 40).finish("Severance S1E1")
            .watch("Arrival", minutes: 10).finish("Andor S1E1")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])

        try await world.openHome()

        #expect(world.continueWatching == ["Arrival", "Heat"])
        #expect(world.nextUp == ["Andor S1E2", "Severance S1E2"])
    }

    @Test("a Continue Watching card plays the episode it shows, with two of one series in progress and one of them also up next")
    func continueWatchingCardsPlayWhatTheyShow() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("lain", in: "Shows", episodes: [3]).series("Kino", in: "Shows", episodes: [2])
            .finish("lain S1E1").watch("Kino S1E1", minutes: 32)
            .watch("lain S1E2", minutes: 35).watch("lain S1E3", minutes: 33)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        #expect(world.continueWatching == ["lain S1E3", "lain S1E2", "Kino S1E1"])
        #expect(world.nextUp == ["lain S1E2"])

        let session = try await world.session(on: den)
        let cards = try #require(world.app.home?.continueWatching)
        #expect(Set(cards.map(\.id)).count == cards.count)
        #expect(cards.map { MediaTileTap.resolve($0.item, on: session, moviePlays: true) }
            == ["lain S1E3", "lain S1E2", "Kino S1E1"].map { .play(ItemID(rawValue: den.itemID(of: $0))) })

        try await world.tap(cards[1])
        #expect(world.playRequest?.item == den.itemID(of: "lain S1E2"))
    }

    @Test("on Apple TV the launch reveal waits for the library list as well as Home, and opens once both have settled")
    func launchWaitsForHomeAndLibraries() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films").watch("Arrival", minutes: 10)
        den.holdResponses(to: .libraryList)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")], launchReveal: .homeAndLibraries)

        let loading = Task { try await world.openHome() }
        try await world.until { world.continueWatching == ["Arrival"] && world.app.home?.isRefreshing == false }
        #expect(world.app.launchGate.releasedAtRawTime == nil)
        #expect(!world.app.isContentReady)

        den.releaseResponses()
        try await loading.value

        #expect(world.app.launchGate.releasedAtRawTime != nil)
        #expect(world.app.isContentReady)
        #expect(world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films"])])
    }

    @Test("on iPhone and iPad the launch reveal opens once Home has settled, without waiting for the library list")
    func launchRevealsOnHome() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films").watch("Arrival", minutes: 10)
        den.holdResponses(to: .libraryList)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")], launchReveal: .home)

        let loading = Task { try await world.openHome() }
        try await world.until { world.continueWatching == ["Arrival"] && world.app.launchGate.releasedAtRawTime != nil }
        #expect(world.app.isContentReady)
        #expect(world.sidebar.isEmpty)

        den.releaseResponses()
        try await loading.value
        #expect(world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films"])])
    }

    @Test("Continue Watching posters carry time left and how far in, Next Up posters the episode and its length")
    func shelfPostersCaptionTheirProgress() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Heat", in: "Films", minutes: 120).watch("Heat", minutes: 40)
            .series("Severance", in: "Shows", episodes: [3]).finish("Severance S1E1").watch("Severance S1E2", minutes: 20)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let home = try #require(world.app.home)

        let continueWatching = home.continueWatching.map { HomeShelfTile(item: $0.item, on: .continueWatching) }
        let nextUp = home.nextUp.map { HomeShelfTile(item: $0.item, on: .nextUp) }

        #expect(continueWatching.map(\.caption) == ["S1 · E2 · 30 min left", "80 min left"])
        #expect(continueWatching.map(\.progress) == [0.4, 1.0 / 3.0])
        #expect(nextUp.map(\.caption) == ["S1 · E2 · 50 min"])
        #expect(nextUp.map(\.progress) == [nil])
        #expect(continueWatching.map(\.text.accessibilityLabel) == ["Severance S1E2", "Heat"])
        #expect(continueWatching.map(\.text.showsTitleUnderArt) == [false, false])
        #expect(continueWatching.map(\.text.footer?.caption) == ["S1 · E2 · 30 min left", "80 min left"])
        #expect(nextUp.map(\.text.footer?.caption) == ["S1 · E2 · 50 min"])
        #expect(nextUp.map(\.text.footer?.progress) == [nil])
        #expect(home.emptyState == nil)
    }

    @Test("the hero reads each new film's eyebrow and title, its overview run into one paragraph or, with none, its year and length, and pages only with more than one film")
    func heroText() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", year: 1995, minutes: 170).overview("A thief.\n\nA cop.\n", of: "Heat")
            .movie("Arrival", in: "Films", year: 2016, minutes: 116)
            .added("Heat", at: Date(timeIntervalSince1970: 1_000)).added("Arrival", at: Date(timeIntervalSince1970: 2_000))
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let home = try #require(world.app.home)

        let texts = home.heroFeed.map { HeroText(entry: $0.entry, regularWidth: true) }
        #expect(Set(texts.map(\.title)) == ["Heat", "Arrival"])
        #expect(texts.allSatisfy { $0.eyebrow == "NEWLY ADDED" && $0.logo == nil })
        #expect(texts.first { $0.title == "Heat" }?.subtitle == .overview("A thief. A cop."))
        #expect(texts.first { $0.title == "Arrival" }?.subtitle == .metadata("2016 · 116 min"))
        #expect(home.heroPages)
        #expect(HomeViewModel.heroNextPageLabel == "Next featured item")

        let carousel = HomeHeroCarouselState()
        carousel.showPage(2)
        #expect(carousel.page(of: home.heroFeed.count) == 0)
        carousel.showPage(-1)
        #expect(carousel.page(of: home.heroFeed.count) == 1)
    }

    @Test("a hero of one film does not page")
    func singleHeroDoesNotPage() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", year: 1995)
            .added("Heat", at: Date(timeIntervalSince1970: 1_000))
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()

        let home = try #require(world.app.home)
        #expect(home.heroFeed.count == 1)
        #expect(!home.heroPages)
    }

    @Test("Home holds its placeholder while its first feed is on the way, then shows the feed")
    func placeholderThenFeed() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films").watch("Heat", minutes: 40)
        den.holdResponses()
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.until { world.app.home?.state == .loading }
        #expect(world.app.homeScreen == .loading)

        den.releaseResponses()
        try await world.openHome()

        #expect(world.app.homeScreen == .loaded)
        #expect(world.continueWatching == ["Heat"])
    }

    @Test("a hero favorite the server never got puts the heart back and raises an alert that dismissing clears; the next one lands and keeps the hero on its page")
    func heroFavoriteFailureAlerts() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films").movie("Arrival", in: "Films")
            .added("Heat", at: Date(timeIntervalSince1970: 1_000)).added("Arrival", at: Date(timeIntervalSince1970: 2_000))
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let home = try #require(world.app.home)
        let pages = home.heroFeed.map(\.id)
        let heat = try #require(home.heroFeed.first { $0.entry.presentation.displayTitle == "Heat" })
        func heart() -> ItemToggle? {
            (home.heroFeed.first { $0.id == heat.id }?.entry.presentation.userData.isFavorite).map(ItemToggle.favorite)
        }

        den.goOffline()
        await home.toggleFavorite(for: heat.entry.presentation.id, source: heat.source.sourceID)

        #expect(home.isShowingFavoriteError)
        #expect(HomeViewModel.favoriteErrorTitle == "Couldn’t Update Favorite")
        #expect(home.favoriteErrorMessage == "Couldn’t find your server. Check the URL, or make sure it’s online.")
        #expect(heart()?.systemImage == "heart")

        home.isShowingFavoriteError = false
        #expect(home.favoriteErrorMessage == nil)

        den.comeBackOnline()
        await home.toggleFavorite(for: heat.entry.presentation.id, source: heat.source.sourceID)

        #expect(!home.isShowingFavoriteError)
        #expect(heart()?.systemImage == "heart.fill")
        #expect(den.isFavorite("Heat"))
        #expect(home.heroFeed.map(\.id) == pages)
    }

    /// Jellyfin derives an item's id from its media path, so two servers over the same library
    /// layout hand out the same id for the same film.
    @Test("two servers that added the same film give the hero a page each, and each page favorites and plays on its own server")
    func heroPagesKeepTheirServers() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
            .added("Heat", at: Date(timeIntervalSince1970: 1_000))
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("Heat", in: "Movies")
            .added("Heat", at: Date(timeIntervalSince1970: 2_000))
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        try await world.openHome()
        let home = try #require(world.app.home)

        #expect(home.heroFeed.count == 2)
        #expect(Set(home.heroFeed.map(\.id)).count == 2)
        #expect(home.heroFeed.map { $0.jellyfinSession?.serverName } == ["Den", "Attic"])

        let atticPage = try #require(home.heroFeed.last)
        await home.toggleFavorite(for: atticPage.entry.presentation.id, source: atticPage.source.sourceID)
        #expect(home.heroFeed.map(\.entry.presentation.userData.isFavorite) == [false, true])
        #expect(attic.isFavorite("Heat"))
        #expect(!den.isFavorite("Heat"))

        world.app.playback.play(atticPage.entry.playTarget.id, in: try #require(atticPage.jellyfinSession))
        #expect(world.playRequest == AppWorld.PlayRequest(item: attic.itemID(of: "Heat"), server: "Attic", fromBeginning: false))
    }

    @Test("the hero's play pill reserves room for its longest episode number, so paging between pages never resizes it")
    func heroPillReservesTheLongestEpisode() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Heat", in: "Films").series("Lost Tapes", in: "Shows", episodes: [120])
            .added("Heat", at: Date(timeIntervalSince1970: 1_000)).added("Lost Tapes S1E120", at: Date(timeIntervalSince1970: 2_000))
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let home = try #require(world.app.home)

        #expect(home.heroFeed.map(\.entry.playTarget.displayTitle) == ["Lost Tapes S1E120", "Heat"])
        #expect(home.heroPlayReserveTitle == "Resume S99 E999")
    }

    @Test("a server with nothing watched and nothing new says Home has nothing yet")
    func emptyHomeSaysSo() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()

        let empty = try #require(world.app.home?.emptyState)
        #expect(empty.title == "Nothing Here Yet")
        #expect(empty.message == "Play something from your library and it will appear here.")
        #expect(world.app.home?.showsHero == false)
    }

    @Test("a relaunch shows the last feed while the server is still answering, then replaces it with the fresh one")
    func cachedFeedShowsBeforeTheNetwork() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films").movie("Heat", in: "Films")
            .watch("Arrival", minutes: 10)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        #expect(world.continueWatching == ["Arrival"])

        den.watch("Heat", minutes: 5)
        den.holdResponses()
        await world.relaunch()
        try await world.openHome()
        #expect(world.continueWatching == ["Arrival"])

        den.releaseResponses()
        try await world.until { world.continueWatching == ["Heat", "Arrival"] }
    }

    @Test("a source change that leaves the signed-in servers alone keeps Home's shelves without reloading them")
    func unrelatedSourceChangeKeepsHome() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Heat", in: "Films").watch("Heat", minutes: 40)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let shown = try #require(world.app.home)

        den.watch("Heat", minutes: 50)
        let libraries = VisibleLibrariesModel(session: try await world.session(on: den), app: world.app)
        await libraries.load()
        await libraries.toggle(try #require(libraries.rows.last).collection)
        try await world.until { world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films"])] }

        #expect(world.app.home === shown)
        #expect(world.minutesWatched("Heat") == 40)
        #expect(world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films"])])
    }

    @Test("signing in to the same server again rebuilds Home on the new session")
    func reSignInRebuildsHome() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Heat", in: "Films").watch("Heat", minutes: 40)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let shown = try #require(world.app.home)
        #expect(world.minutesWatched("Heat") == 40)

        try await world.app.signIn(server: den.url, username: "ana", password: "")
        den.watch("Heat", minutes: 50)
        try await world.until { world.app.home !== shown }
        try await world.until { world.minutesWatched("Heat") == 50 }
    }

    @Test("with two servers, Continue Watching merges both into one timeline")
    func twoServersMerge() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films").movie("Ronin", in: "Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies")
            .movie("Arrival", in: "Movies")
        den.watch("Heat", minutes: 40)
        attic.watch("Arrival", minutes: 10)
        den.watch("Ronin", minutes: 5)
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])

        try await world.openHome()

        #expect(world.continueWatching == ["Ronin", "Arrival", "Heat"])
    }

    /// Jellyfin derives an item's id from its media path, so two servers over the same library
    /// layout hand out the same id for the same film.
    @Test("favoriting a film from one server's Continue Watching card leaves the same film, with the same id, unfavorited on the other server's card")
    func favoriteStaysOnItsServersCard() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("Heat", in: "Movies")
        den.watch("Heat", minutes: 40)
        attic.watch("Heat", minutes: 10)
        #expect(den.itemID(of: "Heat") == attic.itemID(of: "Heat"))
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        try await world.openHome()
        let denSession = try await world.session(on: den)
        let atticSession = try await world.session(on: attic)
        try #require(world.continueWatching == ["Heat", "Heat"])

        let favorite = try #require(world.favoriteEntry(onCardFrom: denSession))
        await world.app.perform(favorite, on: denSession)

        try await world.until { world.favoriteEntry(onCardFrom: denSession)?.title == "Remove from Favorites" }
        #expect(world.favoriteEntry(onCardFrom: atticSession)?.title == "Add to Favorites")
        #expect(den.isFavorite("Heat"))
        #expect(!attic.isFavorite("Heat"))
    }

    @Test("one server being down keeps the other's rows, and its rows come back once it is online again")
    func downServerKeepsTheOthersRows() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("Arrival", in: "Movies")
        den.watch("Heat", minutes: 40)
        attic.watch("Arrival", minutes: 10)
        attic.goOffline()
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])

        try await world.openHome()

        #expect(world.app.home?.state == .loaded)
        #expect(world.continueWatching == ["Heat"])
        #expect(world.app.home?.needsOfflineRepair == true)

        attic.comeBackOnline()
        world.background()
        world.foreground()

        try await world.until { world.continueWatching == ["Arrival", "Heat"] }
        #expect(world.app.home?.needsOfflineRepair == false)
    }

    @Test("every server down shows Home's failure, not an empty feed")
    func everyServerDownFailsHome() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        den.goOffline()
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])

        try await world.openHome()

        #expect(world.app.homeScreen == .failed(message: "Parallax couldn’t reach your servers."))
        #expect(HomeScreen.failureTitle == "Couldn’t Load Home")
    }

    @Test("with only an SMB server, Home says its feed comes from a Jellyfin server and points to the Library")
    func smbOnlyHomeIsUnavailable() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.openHome()

        #expect(world.app.homeScreen == .unavailable)
        #expect(HomeScreen.unavailableTitle == "No Home Feed")
        #expect(HomeScreen.unavailableMessage.hasSuffix("Browse your other libraries from the Library section."))
    }

    @Test("playing a Continue Watching movie and closing the player shows its new progress")
    func dismissingThePlayerRefreshesProgress() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films").movie("Heat", in: "Films")
            .watch("Arrival", minutes: 10).watch("Heat", minutes: 40)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        #expect(world.continueWatching == ["Heat", "Arrival"])
        let session = try await world.session(on: den)
        let arrival = try #require(world.app.home?.continueWatching.last)

        guard case .play(let itemID) = MediaTileTap.resolve(arrival.item, on: session, moviePlays: true) else {
            Issue.record("a Continue Watching movie opened its detail instead of playing")
            return
        }
        world.app.playback.play(itemID, in: session)
        try await world.openPlayer()
        den.watch("Arrival", minutes: 55)
        await world.closePlayer()

        try await world.until { world.continueWatching == ["Arrival", "Heat"] }
        #expect(world.minutesWatched("Arrival") == 55)
    }

    @Test("a server I sign out of while Home still waits for another one leaves nothing of its feed for the next launch")
    func signedOutServerLeavesNoFeedBehind() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films").watch("Heat", minutes: 40)
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Films").movie("Ran", in: "Films").watch("Ran", minutes: 10)
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        try await world.openHome()
        let home = try #require(world.app.home)
        attic.holdResponses()
        let heat = ItemID(rawValue: den.itemID(of: "Heat"))
        world.app.playback.play(heat, in: try await world.session(on: den))
        try await world.openPlayer()
        await world.closePlayer()
        try await world.until { home.isRefreshing && attic.heldResponseCount > 0 }

        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()
        await settings.signOut(try #require(settings.sessions.first { $0.serverName == "Den" }))
        attic.releaseResponses()
        try await world.until { !home.isRefreshing }

        #expect(await world.app.services.snapshots.homeFeed(forServerID: den.id) == nil)
        #expect(await world.app.services.snapshots.homeFeed(forServerID: attic.id) != nil)
    }
}

private extension AppWorld {
    /// The favorite entry of the long-press menu on `session`'s Continue Watching card.
    func favoriteEntry(onCardFrom session: Session) -> MediaTileMenuAction? {
        app.home?.continueWatching.first { $0.source.sourceID == .jellyfin(session.id) }
            .flatMap { card in
                MediaTileMenuAction.menu(for: card.item, on: session, context: MediaTileMenuContext(moviePlaysOnTap: true))
                    .first { if case .toggleFavorite = $0 { true } else { false } }
            }
    }

    /// Taps a Home shelf card, as its `ItemNavigator` does, and opens the player it asks for.
    func tap(_ card: SourcedItem) async throws {
        let session = try #require(card.jellyfinSession)
        guard case .play(let itemID) = MediaTileTap.resolve(card.item, on: session, moviePlays: true) else {
            Issue.record("a Home card opened a detail instead of playing")
            return
        }
        app.playback.play(itemID, in: session)
        try await openPlayer()
    }
}
