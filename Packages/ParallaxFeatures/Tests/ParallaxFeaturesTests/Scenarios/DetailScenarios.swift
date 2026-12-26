import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Detail", .timeLimit(.minutes(1)))
struct DetailScenarios {
    @Test("a half-watched movie's page offers Resume at its saved position, and Play from Beginning on its tile starts over")
    func resumeAndPlayFromBeginning() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films", minutes: 116).watch("Arrival", minutes: 30)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let arrival = ItemID(rawValue: den.itemID(of: "Arrival"))
        let detail = await world.app.movieDetail(arrival, on: session)
        await detail.appeared()

        #expect(detail.playButtonTitle == "Resume")
        detail.play()
        #expect(world.playRequest == AppWorld.PlayRequest(
            item: arrival.rawValue, server: "Den", fromBeginning: false, resumeMinutes: 30
        ))

        world.app.playback.dismiss()
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        try await world.until { !world.app.playback.isPlayerPresent }

        try await world.openHome()
        let tile = try #require(world.app.home?.continueWatching.first)
        let menu = MediaTileMenuAction.menu(for: tile.item, on: session, context: MediaTileMenuContext(moviePlaysOnTap: true))
        #expect(menu.map(\.title) == ["View Details", "Play from Beginning", "Add to Favorites", "Mark as Watched"])
        #expect(menu.map(\.systemImage) == ["info.circle", "gobackward", "heart", "checkmark.circle"])
        await world.app.perform(.playFromBeginning(arrival), on: session)

        #expect(world.playRequest == AppWorld.PlayRequest(item: arrival.rawValue, server: "Den", fromBeginning: true))
    }

    @Test("a watched movie whose server kept the last position offers Play from the start, not Resume")
    func watchedMovieWithLeftoverPositionPlays() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films", minutes: 116).finish("Arrival", leavingPositionAt: 30)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let arrival = ItemID(rawValue: den.itemID(of: "Arrival"))
        let detail = await world.app.movieDetail(arrival, on: try await world.session(on: den))
        await detail.appeared()

        #expect(detail.playButtonTitle == "Play")
    }

    @Test("finishing a movie from its page and closing the player dims the page while it asks the server, then turns Resume back into Play")
    func movieRefreshesAfterPlayback() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films", minutes: 116).watch("Arrival", minutes: 30)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Arrival")), on: try await world.session(on: den))
        await detail.appeared()
        #expect(detail.playButtonTitle == "Resume")
        detail.play()
        try await world.openPlayer()
        try await world.streamPlays(at: .seconds(6900), of: .seconds(6960))
        try await world.until { den.playbackReports.count == 1 }

        den.finish("Arrival")
        den.holdResponses()
        let closing = world.dismissPlayer()
        try await world.until { den.heldResponseCount > 0 }
        den.answerHeldResponses()
        await closing.value
        try await world.until { detail.isRefreshing }
        #expect(detail.playButtonTitle == "Resume")
        den.releaseResponses()

        try await world.until { detail.playButtonTitle == "Play" && !detail.isRefreshing }
    }

    @Test("finishing an episode from the series page and closing the player dims the page while it asks the server, then moves Resume on to the next one")
    func seriesRefreshesAfterPlayback() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3]).finish("Severance S1E1")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        await detail.appeared()
        #expect(detail.playAction.title == "Resume S1 E2")
        detail.play()
        try await world.openPlayer()

        den.finish("Severance S1E2")
        den.holdResponses(to: .episodes)
        await world.closePlayer()
        try await world.until { detail.isRefreshing }
        #expect(detail.playAction.title == "Resume S1 E2")
        den.releaseResponses()

        try await world.until { detail.playAction.title == "Resume S1 E3" && !detail.isRefreshing }
        #expect(detail.populatedSeasons.flatMap { detail.episodes(for: $0.id) }.map(\.userData.played) == [true, true, false])
    }

    @Test("a server that stops answering as the player closes leaves a movie or series page as it was")
    func unreachableServerAfterPlaybackKeepsThePage() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Arrival", in: "Films", minutes: 116).watch("Arrival", minutes: 30)
            .series("Severance", in: "Shows", episodes: [3]).finish("Severance S1E1")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let movie = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Arrival")), on: session)
        let series = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: session)
        await movie.appeared()
        await series.appeared()
        let moviePage = movie.phase
        let episodes = series.populatedSeasons.flatMap { series.episodes(for: $0.id) }
        #expect(episodes.count == 3)
        series.play()
        try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(3000))
        try await world.until { den.playbackReports.count == 1 }

        den.holdResponses()
        let closing = world.dismissPlayer()
        try await world.until { den.heldResponseCount > 0 }
        den.answerHeldResponses()
        await closing.value
        try await world.until { movie.isRefreshing && series.isRefreshing }
        den.goOffline()
        den.releaseResponses()
        try await world.until { !movie.isRefreshing && !series.isRefreshing }

        #expect(movie.phase == moviePage)
        #expect(movie.playButtonTitle == "Resume")
        #expect(series.populatedSeasons.flatMap { series.episodes(for: $0.id) } == episodes)
        #expect(series.playAction.title == "Resume S1 E2")
    }

    @Test("a server that answers for one season and fails on the rest as the player closes updates that season and leaves the others and Resume as they were")
    func partlyAnsweredRefreshKeepsTheRest() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2, 1]).finish("Severance S1E1")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        await detail.appeared()
        detail.play()
        try await world.openPlayer()

        den.finish("Severance S1E2")
        den.fail(.episodes(season: 2), status: 500)
        den.fail(.nextUp, status: 500)
        await world.closePlayer()

        let watched = { detail.populatedSeasons.map { detail.episodes(for: $0.id).map(\.userData.played) } }
        try await world.until { watched().first == [true, true] && !detail.isRefreshing }
        #expect(watched() == [[true, true], [false]])
        #expect(detail.playAction.title == "Resume S1 E2")
    }

    @Test("a server that fails on the episodes as the player closes still moves Resume on to the next one")
    func resumeMovesOnWithoutTheEpisodes() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3]).finish("Severance S1E1")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        await detail.appeared()
        detail.play()
        try await world.openPlayer()

        den.finish("Severance S1E2")
        den.fail(.episodes(season: 1), status: 500)
        await world.closePlayer()

        try await world.until { detail.playAction.title == "Resume S1 E3" && !detail.isRefreshing }
        #expect(detail.populatedSeasons.flatMap { detail.episodes(for: $0.id) }.map(\.userData.played) == [true, false, false])
    }

    @Test("a series with its first episode watched offers to resume at the next one")
    func seriesOffersTheNextEpisode() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3]).finish("Severance S1E1")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        await detail.appeared()

        #expect(detail.playAction.title == "Resume S1 E2")
        detail.play()

        #expect(world.playRequest == AppWorld.PlayRequest(
            item: den.itemID(of: "Severance S1E2"), server: "Den", fromBeginning: false
        ))
    }

    @Test("marking an episode watched from its shelf moves the series on to the episode after it")
    func markingAnEpisodeWatchedUpdatesTheSeries() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3]).finish("Severance S1E1")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: session)
        await detail.appeared()
        let series = try #require(detail.phase.header?.item)
        let season = try #require(detail.populatedSeasons.first)
        let second = try #require(detail.episodes(for: season.id).first { $0.name == "Severance S1E2" })
        #expect(MediaTileMenuAction.menu(for: series, on: session).map(\.title) == ["Add to Favorites", "Mark All Watched"])

        let menu = MediaTileMenuAction.menu(for: .episode(second), on: session, context: MediaTileMenuContext(showsGoToSeries: false))
        #expect(menu == [.togglePlayed(second.id, played: false)])
        #expect(menu.map(\.title) == ["Mark as Watched"])
        await world.app.perform(.togglePlayed(second.id, played: false), on: session)

        try await world.until { detail.playAction.title == "Resume S1 E3" }
        #expect(detail.episodes(for: season.id).map(\.userData.played) == [true, true, false])
    }

    @Test("a series resumed at its hundredth episode keeps the play pill's width, so Favorite stays put")
    func hundredthEpisodeFitsThePill() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Lost Tapes", in: "Shows", episodes: [100]).finish("Lost Tapes S1E99")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Lost Tapes")), on: try await world.session(on: den))
        den.holdResponses(to: .episodes)
        let load = Task { await detail.appeared() }
        try await world.until { den.heldResponseCount == 1 }
        #expect(holds("Resume S1 E100", within: detail.playReserveTitle))

        den.releaseResponses()
        await load.value
        #expect(detail.playAction.title == "Resume S1 E100")
        #expect(holds(detail.playAction.title, within: detail.playReserveTitle))
    }

    @Test("a series page lays out before its episodes arrive, with its shelves loading and a Play pill that says so, then shelves the season")
    func seriesPageBeforeItsEpisodes() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        den.holdResponses(to: .episodes)
        let load = Task { await detail.appeared() }
        try await world.until { den.heldResponseCount == 1 }

        #expect(detail.phase.title == "Severance")
        #expect(detail.episodesLoading)
        #expect(detail.playAction.title == "Play" && detail.playAction.availability == .loading)
        #expect(detail.playAction.accessibilityHint == "Loading episodes")

        den.releaseResponses()
        await load.value
        #expect(!detail.episodesLoading)
        #expect(detail.populatedSeasons.map(\.name) == ["Season 1"])
        #expect(detail.playAction.title == "Play")
        #expect(detail.playAction.target == ItemID(rawValue: den.itemID(of: "Severance S1E1")))
    }

    @Test("a movie or series page left while it loads is still loading, not failed, and loads when I come back to it")
    func pageLeftWhileLoading() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .movie("Arrival", in: "Films").series("Severance", in: "Shows", episodes: [3])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let movie = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Arrival")), on: session)
        let series = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: session)
        den.holdResponses()
        let opening = [Task { await movie.appeared() }, Task { await series.appeared() }]
        try await world.until { den.heldResponseCount >= 2 }

        for page in opening {
            page.cancel()
            await page.value
        }
        #expect(movie.phase == .loading)
        #expect(series.phase == .loading)

        den.releaseResponses()
        await movie.appeared()
        await series.appeared()
        #expect(movie.phase.title == "Arrival")
        #expect(series.phase.title == "Severance")

        den.holdResponses()
        await movie.appeared()
        await series.appeared()
        #expect(den.heldResponseCount == 0, "a loaded page asks again")
    }

    @Test("a series page left while its episodes load keeps its header, and gets its shelves when I come back to it")
    func seriesPageLeftBeforeItsEpisodes() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        den.holdResponses(to: .episodes)
        let opening = Task { await detail.appeared() }
        try await world.until { den.heldResponseCount == 1 }
        opening.cancel()
        await opening.value
        #expect(detail.phase.title == "Severance")
        #expect(detail.populatedSeasons.isEmpty)

        den.releaseResponses()
        den.holdResponses(to: .itemDetail)
        let returning = Task { await detail.appeared() }
        try await world.until { den.heldResponseCount == 1 && detail.episodesLoading }
        #expect(detail.phase.title == "Severance")
        den.releaseResponses()
        await returning.value

        #expect(detail.populatedSeasons.map(\.name) == ["Season 1"])
        #expect(detail.playAction.isReady)
    }

    @Test("a series whose next episode the server fails to name works it out from its episodes: the one under way, else the first unwatched")
    func resumeWithoutNextUp() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2, 2]).finish("Severance S1E1").watch("Severance S2E1", minutes: 20)
            .series("Andor", in: "Shows", episodes: [2, 2]).finish("Andor S1E1")
            .series("Bluey", in: "Shows", episodes: [2]).finish("Bluey S1E1").finish("Bluey S1E2")
        den.fail(.nextUp, status: 500)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        var titles: [String] = []
        for name in ["Severance", "Andor", "Bluey"] {
            let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: name)), on: session)
            await detail.appeared()
            titles.append(detail.playAction.title)
        }

        #expect(titles == ["Resume S2 E1", "Resume S1 E2", "Play"])
    }

    @Test("a series with no episodes settles on a dimmed Play that says there is nothing to play")
    func seriesWithNoEpisodes() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Empty Season", in: "Shows", episodes: [0]).series("No Seasons", in: "Shows", episodes: [])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        for name in ["Empty Season", "No Seasons"] {
            let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: name)), on: try await world.session(on: den))

            await detail.appeared()

            #expect(!detail.episodesLoading)
            #expect(detail.playAction.title == "Play" && detail.playAction.availability == .unavailable)
            #expect(detail.playAction.accessibilityHint == "No episodes available")
        }
    }

    @Test("tapping an episode on its season shelf plays that episode, not the one the series would resume")
    func episodeTilePlaysItsEpisode() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3]).finish("Severance S1E1")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        await detail.appeared()
        let season = try #require(detail.populatedSeasons.first)
        let third = try #require(detail.episodes(for: season.id).last)

        detail.play(third)

        #expect(world.playRequest == AppWorld.PlayRequest(item: den.itemID(of: "Severance S1E3"), server: "Den", fromBeginning: false))
    }

    @Test("a series page's heart favorites the series on its server, and a change the server never got puts it back")
    func seriesFavorite() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        await detail.appeared()
        #expect([detail.favoriteToggle.accessibilityLabel, detail.favoriteToggle.systemImage] == ["Add to Favorites", "heart"])
        #expect(!detail.favoriteToggle.isSelected)

        await detail.toggleFavorite()

        #expect([detail.favoriteToggle.accessibilityLabel, detail.favoriteToggle.systemImage] == ["Remove from Favorites", "heart.fill"])
        #expect(detail.favoriteToggle.isSelected)
        #expect(den.isFavorite("Severance"))

        den.goOffline()
        await detail.toggleFavorite()

        #expect(detail.favoriteToggle.isSelected)
        #expect(den.isFavorite("Severance"))
    }

    @Test("a series page heads with its ratings, and a series with none has no fact line")
    func seriesHeroLine() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [1]).rating(of: "Severance", community: 8.7, official: "TV-MA")
            .series("Pilot Only", in: "Shows", episodes: [1])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let rated = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: session)
        let bare = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Pilot Only")), on: session)
        await rated.appeared()
        await bare.appeared()

        #expect(rated.phase.header?.metadata?.textParts == ["★ 8.7", "TV-MA"])
        #expect(bare.phase.title == "Pilot Only" && bare.phase.header?.metadata == nil)
    }

    @Test("favoriting one title from two pages at once sends the server one request, and both pages end on the heart")
    func favoritingTwiceAtOnceSendsOneRequest() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let heat = ItemID(rawValue: den.itemID(of: "Heat"))
        let page = await world.app.movieDetail(heat, on: session)
        let other = await world.app.movieDetail(heat, on: session)
        await page.appeared()
        await other.appeared()
        den.holdResponses(to: .favorites)

        let first = Task { await page.toggleFavorite() }
        try await world.until { den.heldResponseCount == 1 }
        await other.toggleFavorite()
        #expect(den.heldResponseCount == 1)
        den.releaseResponses()
        await first.value

        #expect(page.isFavorite)
        try await world.until { other.isFavorite }
        #expect(den.isFavorite("Heat"))
    }

    @Test("marking a title watched while its favorite is still on its way marks it watched, and both land")
    func markingWatchedDuringAFavoriteGoesThrough() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let page = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Heat")), on: session)
        await page.appeared()
        den.holdResponses(to: .favorites)
        let favoriting = Task { await page.toggleFavorite() }
        try await world.until { den.heldResponseCount == 1 }

        await page.togglePlayed()

        #expect(page.isPlayed)
        den.releaseResponses()
        await favoriting.value
        #expect(page.isFavorite)
        #expect(den.isFavorite("Heat"))
    }

    @Test("a favorite the server never got puts the heart back, and no other screen shows it")
    func failedFavoriteChangesNothing() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", year: 1995).movie("Arrival", in: "Films", year: 2016)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let grid = try await world.openLibrary("Films", on: den)
        await grid.load()
        let heat = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Heat")), on: session)
        let arrival = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Arrival")), on: session)
        await heat.appeared()
        await arrival.appeared()

        den.goOffline()
        await heat.toggleFavorite()
        #expect(!heat.isFavorite)
        den.comeBackOnline()
        await arrival.toggleFavorite()

        try await world.until { grid.items.first { $0.displayTitle == "Arrival" }?.userData.isFavorite == true }
        #expect(grid.items.first { $0.displayTitle == "Heat" }?.userData.isFavorite == false)
        #expect(!den.isFavorite("Heat"))
    }
}

extension DetailScenarios {
    @Test("a movie's page heads with its year and running time, and its watched control tells VoiceOver what a tap does, reading as selected once watched")
    func watchedControlNamesTheAction() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Arrival", in: "Films", year: 2016, minutes: 116)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Arrival")), on: try await world.session(on: den))
        await detail.appeared()
        #expect(detail.phase.header?.metadata?.textParts == ["2016", "116 min"])
        #expect([detail.playedToggle.accessibilityLabel, detail.playedToggle.systemImage] == ["Mark Watched", "checkmark"])
        #expect(!detail.playedToggle.isSelected)
        #expect(detail.playedToggle == .played(false))

        await detail.togglePlayed()

        #expect(detail.playedToggle.systemImage == "checkmark.circle.fill")
        #expect(detail.playedToggle.accessibilityLabel == "Mark Unwatched")
        #expect(detail.playedToggle.isSelected)
    }

    // Changed: VoiceOver read nothing of an episode's bar; it reads how much is watched.
    @Test("a series page shelves only the seasons with episodes, and each episode tile shows its number, check, progress and time, and VoiceOver reads the check or how much is watched")
    func seasonShelvesAndEpisodeTiles() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3, 0, 1])
            .finish("Severance S1E1").watch("Severance S1E2", minutes: 20)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        await detail.appeared()

        #expect(detail.populatedSeasons.map(\.name) == ["Season 1", "Season 3"])
        let tiles = detail.populatedSeasons.flatMap { detail.episodes(for: $0.id) }.map(detail.tile(for:))
        #expect(tiles.map(\.title) == ["1. Severance S1E1", "2. Severance S1E2", "3. Severance S1E3", "1. Severance S3E1"])
        #expect(tiles.map(\.badge) == [.watched, .none, .none, .none])
        #expect(tiles.map(\.progress) == [nil, 0.4, nil, nil])
        #expect(tiles.map(\.caption) == ["50 min", "30 min left", "50 min", "50 min"])
        #expect(tiles.map(\.text.accessibilityLabel) == [
            "1. Severance S1E1, 50 min", "2. Severance S1E2, 30 min left", "3. Severance S1E3, 50 min", "1. Severance S3E1, 50 min",
        ])
        #expect(tiles.map(\.text.footer?.caption) == [nil, nil, nil, nil])
        #expect(tiles.map(\.text.footer?.progress) == [nil, 0.4, nil, nil])
        #expect(tiles.map { $0.badge.accessibilityValue(beside: $0.text.footer) } == ["Watched", "40% watched", "", ""])
    }

    @Test("an overview that is only a line break counts as none: the placeholder on a wide page, nothing on a phone, and no section when nothing else is there")
    func blankOverviewIsNoOverview() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films", genres: ["Drama"]).overview("\n", of: "Arrival")
            .movie("Heat", in: "Films").overview("\n", of: "Heat")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let arrival = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Arrival")), on: session)
        let heat = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Heat")), on: session)
        await arrival.appeared()
        await heat.appeared()

        let wide = try #require(arrival.info?.overviewColumn(compact: false))
        #expect(wide.overview == nil)
        #expect(wide.placeholder == "No overview available")
        #expect(arrival.info?.overviewColumn(compact: true) == nil)
        #expect(heat.info == nil)
    }
}

/// True when each of `title`'s season and episode numbers has no more digits than the reserve's.
private func holds(_ title: String, within reserve: String) -> Bool {
    func digits(_ copy: String) -> (season: Int, episode: Int) {
        guard let match = copy.wholeMatch(of: /Resume S(\d+) E(\d+)/) else { return (0, 0) }
        return (match.1.count, match.2.count)
    }
    let (title, reserve) = (digits(title), digits(reserve))
    return title.season <= reserve.season && title.episode <= reserve.episode
}
