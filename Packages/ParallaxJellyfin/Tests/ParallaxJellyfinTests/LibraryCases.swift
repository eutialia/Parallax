import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

/// Browsing a Jellyfin library, entered where ParallaxFeatures enters:
/// `LibraryRepositoryStore.repository(for:)`, over the fake server.
@Suite("Browsing Jellyfin", .timeLimit(.minutes(1)))
struct LibraryCases {
    private static let ana = "ana"

    private static func library(_ server: FakeJellyfinServer) async -> (LibraryRepository, JellyfinStack) {
        let stack = JellyfinStack()
        return (await stack.library(server.session(signedInAs: ana)), stack)
    }

    private static func films() -> FakeJellyfinServer {
        FakeJellyfinServer().user(ana).library("Films")
            .movie("Heat", in: "Films", year: 1995, genres: ["Crime"])
            .movie("Alien", in: "Films", year: 1979, genres: ["Horror", "Sci-Fi"])
            .movie("Ran", in: "Films", year: 1985, genres: ["Drama"])
    }

    private static func titles(_ page: Page<Item>) -> [String] { page.items.map(\.displayTitle) }

    // MARK: - Libraries and pages

    @Test("The libraries list as the server names and types them")
    func libraries() async throws {
        let den = FakeJellyfinServer().user(Self.ana).library("Films").library("Shows", of: .shows)
        let (library, _) = await Self.library(den)

        let collections = try await library.collections()

        #expect(collections.map(\.name) == ["Films", "Shows"])
        #expect(collections.map(\.collectionType) == [.movies, .tvShows])
    }

    @Test("A library pages through its items fifty at a time and stops at the last")
    func paging() async throws {
        let den = FakeJellyfinServer().user(Self.ana).library("Films")
            .library("Shows", of: .shows).series("Dark", in: "Shows", episodes: [1])
        for number in 1 ... 120 { den.movie(String(format: "Film %03d", number), in: "Films") }
        let (library, _) = await Self.library(den)
        let films = try await library.collection(named: "Films")
        let byTitle = ItemSort(field: .title, direction: .ascending)

        var pages: [Page<Item>] = [try await library.items(in: .collection(films.id), filter: ItemFilter(), sort: byTitle, cursor: nil)]
        while let cursor = pages.last?.nextCursor {
            pages.append(try await library.items(in: .collection(films.id), filter: ItemFilter(), sort: byTitle, cursor: cursor))
        }

        #expect(pages.map(\.items.count) == [50, 50, 20])
        #expect(pages.flatMap(\.items).map(\.displayTitle) == (1 ... 120).map { String(format: "Film %03d", $0) })
        #expect(pages.first?.total == 120)
    }

    @Test("A page that comes back empty ends the paging, whatever total the server claims")
    func emptyPageEnds() async throws {
        let den = Self.films()
        den.overReportTotals(by: 60)
        let (library, _) = await Self.library(den)
        let films = try await library.collection(named: "Films")

        let page = try await library.items(in: .collection(films.id), filter: ItemFilter(), sort: .defaultForLibrary,
                                           cursor: .startIndex(3))

        #expect(page.items.isEmpty)
        #expect(page.nextCursor == nil)
    }

    @Test("Each sort field orders the library its way, both directions",
          arguments: ItemSort.Field.allCases, [ItemSort.Direction.ascending, .descending])
    func sorting(field: ItemSort.Field, direction: ItemSort.Direction) async throws {
        let den = Self.films()
            .added("Heat", at: Date(timeIntervalSince1970: 1_000)).added("Alien", at: Date(timeIntervalSince1970: 2_000))
            .added("Ran", at: Date(timeIntervalSince1970: 3_000))
            .rating(of: "Heat", community: 8.3, official: "R").rating(of: "Alien", community: 8.5, official: "PG-13")
            .rating(of: "Ran", community: 8.1, official: "G")
        let (library, _) = await Self.library(den)
        let ascending = switch field {
        case .title: ["Alien", "Heat", "Ran"]
        case .releaseDate: ["Alien", "Ran", "Heat"]
        case .dateAdded: ["Heat", "Alien", "Ran"]
        case .communityRating: ["Ran", "Heat", "Alien"]
        case .officialRating: ["Ran", "Alien", "Heat"]
        }

        let titles = try await library.titles(in: library.collection(named: "Films"), sort: ItemSort(field: field, direction: direction))

        #expect(titles == (direction == .ascending ? ascending : ascending.reversed()))
    }

    @Test("A genre narrows the library to the titles that carry it, and the library lists its genres")
    func genres() async throws {
        let den = Self.films().library("Docs").movie("Baraka", in: "Docs", genres: ["Documentary"])
        let (library, _) = await Self.library(den)
        let films = try await library.collection(named: "Films")

        let horror = try await library.items(in: .collection(films.id), filter: ItemFilter(genres: ["Horror"]),
                                             sort: .defaultForLibrary, cursor: nil)

        #expect(Self.titles(horror) == ["Alien"])
        #expect(try await library.genres(in: .collection(films.id)) == ["Crime", "Drama", "Horror", "Sci-Fi"])
    }

    @Test("Favorites span every library, list the genres of the films and shows in them once each, not of a starred album, and narrow to one")
    func favorites() async throws {
        let den = Self.films().library("Shows", of: .shows).series("Severance", in: "Shows", genres: ["Drama", "Sci-Fi"], episodes: [2])
            .library("Music", of: .music).album("Kind of Blue", in: "Music", genres: ["Jazz"])
            .favorite("Alien").favorite("Severance").favorite("Kind of Blue")
        let (library, _) = await Self.library(den)

        let page = try await library.items(in: .favorites, filter: ItemFilter(), sort: .defaultForLibrary, cursor: nil)

        #expect(Set(Self.titles(page)) == ["Alien", "Severance"])
        #expect(try await library.genres(in: .favorites) == ["Drama", "Horror", "Sci-Fi"])
        let drama = try await library.items(in: .favorites, filter: ItemFilter(genres: ["Drama"]), sort: .defaultForLibrary, cursor: nil)
        #expect(Self.titles(drama) == ["Severance"])
    }

    @Test("A film's row carries its subtitles badge from the server's flag, with no streams fetched")
    func browseBadge() async throws {
        let den = Self.films().streams("Ran", subtitles: [.init(language: "eng", title: "English", .srt("1\n"))])
        let (library, _) = await Self.library(den)

        let page = try await library.items(in: .collection(library.collection(named: "Films").id), filter: ItemFilter(),
                                           sort: .defaultForLibrary, cursor: nil)

        let badged = page.items.compactMap { item -> String? in
            guard case .movie(let movie) = item, movie.hasSubtitles else { return nil }
            return movie.title
        }
        #expect(badged == ["Ran"])
        #expect(den.requests(to: "/Items").allSatisfy { !$0.values("fields").contains("MediaStreams") })
    }

    // MARK: - Details

    @Test("A film's detail carries its tagline, chapters in order with the pictures the server made of them, picture size and subtitles badge")
    func filmDetail() async throws {
        let den = Self.films()
            .tagline(of: "Heat", "A Los Angeles crime saga")
            .chapters(of: "Heat", [("Opening", 0), ("The Bank", 3_600), ("Airport", 9_000)])
            .chapterImages(of: "Heat", ["c0", nil, "c2"])
            .streams("Heat", subtitles: [.init(language: "eng", title: "English", .srt("1\n"))])
        let (library, _) = await Self.library(den)

        guard case .movie(let detail) = try await library.detail(for: ItemID(rawValue: den.itemID(of: "Heat"))) else {
            Issue.record("expected a film's detail")
            return
        }

        #expect(detail.tagline == "A Los Angeles crime saga")
        #expect(detail.chapters.map(\.name) == ["Opening", "The Bank", "Airport"])
        #expect(detail.chapters.map(\.index) == [0, 1, 2])
        #expect(detail.chapters.map(\.start) == [.zero, .seconds(3_600), .seconds(9_000)])
        #expect(detail.chapters.map(\.imageTag) == [ImageTag(rawValue: "c0"), nil, ImageTag(rawValue: "c2")])
        #expect(detail.movie.width == 1920)
        #expect(detail.movie.hasSubtitles)
    }

    @Test("A show's detail and a film's detail each ask the server once")
    func detailRequests() async throws {
        let den = Self.films().library("Shows", of: .shows).series("Severance", in: "Shows", episodes: [2])
        let (library, _) = await Self.library(den)

        _ = try await library.detail(for: ItemID(rawValue: den.itemID(of: "Severance")))
        let showRequests = den.requests(to: "/Items").count
        _ = try await library.detail(for: ItemID(rawValue: den.itemID(of: "Heat")))

        #expect(showRequests == 1)
        #expect(den.requests(to: "/Items").count == 2)
    }

    @Test("The detail of an item the server no longer has fails")
    func missingDetail() async throws {
        let den = Self.films()
        let (library, _) = await Self.library(den)

        await #expect(throws: AppError.self) { try await library.detail(for: ItemID(rawValue: "item-gone")) }
        #expect(den.requests(to: "/Items").count == 1)
    }

    // MARK: - Shows

    @Test("A show lists its seasons, and a season its episodes in order with what was watched")
    func seasonsAndEpisodes() async throws {
        let den = FakeJellyfinServer().user(Self.ana).library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3, 2])
            .finish("Severance S1E1")
        let (library, _) = await Self.library(den)

        let seasons = try await library.seasons(of: ItemID(rawValue: den.itemID(of: "Severance")))
        let episodes = try await library.episodes(of: try #require(seasons.first).id)

        #expect(seasons.map(\.name) == ["Season 1", "Season 2"])
        #expect(episodes.map(\.name) == ["Severance S1E1", "Severance S1E2", "Severance S1E3"])
        #expect(episodes.map(\.userData.played) == [true, false, false])
    }

    @Test("A show resumes at its next episode, and a show watched to the end has none")
    func resumeEpisode() async throws {
        let den = FakeJellyfinServer().user(Self.ana).library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2]).series("Dark", in: "Shows", episodes: [1])
            .finish("Severance S1E1").finish("Dark S1E1")
        let (library, _) = await Self.library(den)

        let next = try await library.resumeEpisode(forSeries: ItemID(rawValue: den.itemID(of: "Severance")))
        let none = try await library.resumeEpisode(forSeries: ItemID(rawValue: den.itemID(of: "Dark")))

        #expect(next?.name == "Severance S1E2")
        #expect(none == nil)
    }

    @Test("An episode's neighbours cross into the next season")
    func neighbours() async throws {
        let den = FakeJellyfinServer().user(Self.ana).library("Shows", of: .shows).series("Severance", in: "Shows", episodes: [2, 2])
        let (library, _) = await Self.library(den)

        let around = try await library.adjacentEpisodes(seriesID: ItemID(rawValue: den.itemID(of: "Severance")),
                                                        episodeID: ItemID(rawValue: den.itemID(of: "Severance S1E2")))

        #expect(around.previous?.name == "Severance S1E1")
        #expect(around.next?.name == "Severance S2E1")
    }

    @Test("An episode's intro reaches the player as a span it can skip")
    func intro() async throws {
        let den = FakeJellyfinServer().user(Self.ana).library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [1]).intro(of: "Severance S1E1", from: 5, to: 90)
        let (library, _) = await Self.library(den)

        let segments = try await library.mediaSegments(for: ItemID(rawValue: den.itemID(of: "Severance S1E1")))

        #expect(segments.map(\.kind) == [.intro])
        #expect(segments.first.map { $0.contains(seconds: 5) && !$0.contains(seconds: 90) } == true)
        #expect(den.requests.last?.values("includeSegmentTypes") == ["Intro", "Recap", "Outro"])
    }

    // MARK: - Home

    @Test("Continue Watching and Next Up list what the server holds, an episode wearing its season's art, else its show's")
    func homeShelves() async throws {
        let den = FakeJellyfinServer().user(Self.ana).library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3]).series("Dark", in: "Shows", episodes: [2])
            .artwork("Season 1").artwork("Dark")
            .finish("Severance S1E1").watch("Severance S1E2", minutes: 10).finish("Dark S1E1")
        let (library, _) = await Self.library(den)

        let continuing = try await library.continueWatching()
        let nextUp = try await library.nextUp()

        guard case .episode(let resumed)? = continuing.first, case .episode(let dark)? = nextUp.first(where: { $0.displayTitle == "Dark S1E2" })
        else {
            Issue.record("expected episodes, got \(continuing) and \(nextUp)")
            return
        }
        #expect(resumed.name == "Severance S1E2")
        #expect(resumed.seasonImageRef?.itemID == resumed.seasonID)
        #expect(dark.seasonImageRef == nil)
        #expect(dark.seriesImageRef?.itemID == dark.seriesID)
    }

    @Test("A Home of films alone asks for no episode artwork")
    func homeOfFilms() async throws {
        let den = Self.films().watch("Heat", minutes: 20)
        let (library, _) = await Self.library(den)

        #expect(try await library.continueWatching().map(\.displayTitle) == ["Heat"])
        #expect(den.requests(to: "/Items").isEmpty)
    }

    @Test("The hero lists what was added newest first: a new episode as itself, a new show from its first episode, by the show's own date")
    func hero() async throws {
        let day: TimeInterval = 24 * 60 * 60
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let den = Self.films().library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [6]).series("Dark", in: "Shows", episodes: [3])
            .series("Pluribus", in: "Shows", episodes: [1])
            .added("Heat", at: now.addingTimeInterval(-3 * day))
            .added("Pluribus", at: now.addingTimeInterval(-2 * day)).added("Pluribus S1E1", at: now.addingTimeInterval(-2 * day))
            .added("Dark", at: now.addingTimeInterval(-100 * day)).added("Dark S1E3", at: now.addingTimeInterval(-day))
            .added("Severance", at: now)
        for episode in 4 ... 6 { den.added("Severance S1E\(episode)", at: now.addingTimeInterval(Double(episode))) }
        let (library, _) = await Self.library(den)

        let hero = try await library.homeHeroFeed()

        #expect(hero.map(\.presentation.displayTitle) == ["Severance", "Dark", "Pluribus", "Heat"])
        #expect(hero.map(\.playTarget.displayTitle) == ["Severance S1E1", "Dark S1E3", "Pluribus S1E1", "Heat"])
        #expect(hero.map(\.eyebrow) == [.newlyAdded, .newEpisodeAvailable, .newlyAdded, .newlyAdded])
        #expect(den.requests(to: "/Shows/NextUp").map { $0.values("seriesId") } == [[den.itemID(of: "Severance")]])
    }

    @Test("A new show whose first episode is among the newest asks the server for no first episode")
    func heroWithFirstEpisode() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let den = FakeJellyfinServer().user(Self.ana).library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3]).added("Severance", at: now)
        for episode in 1 ... 3 { den.added("Severance S1E\(episode)", at: now.addingTimeInterval(Double(episode))) }
        let (library, _) = await Self.library(den)

        let hero = try await library.homeHeroFeed()

        #expect(hero.map(\.playTarget.displayTitle) == ["Severance S1E1"])
        #expect(den.requests(to: "/Shows/NextUp").isEmpty)
    }

    // MARK: - Search

    @Test("A search finds films, shows and episodes apart, each scope asking for its own kind",
          arguments: [SearchScope.all, .movies, .series, .episodes])
    func search(scope: SearchScope) async throws {
        let den = Self.films().library("Shows", of: .shows).series("Heated Rivalry", in: "Shows", episodes: [1])
        den.movie("Heat Wave", in: "Films")
        let (library, _) = await Self.library(den)

        let results = try await library.search("heat", scope: scope)

        let expected: (movies: Set<String>, series: Set<String>, episodes: Set<String>) = switch scope {
        case .all: (["Heat", "Heat Wave"], ["Heated Rivalry"], ["Heated Rivalry S1E1"])
        case .movies: (["Heat", "Heat Wave"], [], [])
        case .series: ([], ["Heated Rivalry"], [])
        case .episodes: ([], [], ["Heated Rivalry S1E1"])
        }
        #expect(Set(results.movies.map(\.title)) == expected.movies)
        #expect(Set(results.series.map(\.title)) == expected.series)
        #expect(Set(results.episodes.map(\.name)) == expected.episodes)
    }

    @Test("A flood of matching episodes leaves room for the film that matches too")
    func searchFlood() async throws {
        let den = FakeJellyfinServer().user(Self.ana).library("Shows", of: .shows)
            .series("Heat Squad", in: "Shows", episodes: [60])
            .library("Films").movie("Heat", in: "Films")
        let (library, _) = await Self.library(den)

        let all = try await library.search("heat", scope: .all)
        let films = try await library.search("heat", scope: .movies)

        #expect(all.movies.map(\.title) == ["Heat"])
        #expect(films.movies.map(\.title) == ["Heat"])
    }

    @Test("A search of only spaces asks the server nothing")
    func blankSearch() async throws {
        let den = Self.films()
        let (library, _) = await Self.library(den)

        #expect(try await library.search("   ", scope: .all) == .empty)
        #expect(den.searchTerms.isEmpty)
    }

    // MARK: - Marks

    @Test("A favorite and a watched mark are set and cleared on the server, which answers with the new state")
    func marks() async throws {
        let den = Self.films()
        let (library, _) = await Self.library(den)
        let heat = ItemID(rawValue: den.itemID(of: "Heat"))

        let favorited = try await library.setFavorite(itemID: heat, isFavorite: true)
        let unfavorited = try await library.setFavorite(itemID: heat, isFavorite: false)
        let watched = try await library.setPlayed(itemID: heat, isPlayed: true)
        let wasFavorite = den.isFavorite("Heat")
        let unwatched = try await library.setPlayed(itemID: heat, isPlayed: false)

        #expect([favorited.isFavorite, unfavorited.isFavorite, wasFavorite] == [true, false, false])
        #expect([watched.played, unwatched.played] == [true, false])
    }

    // MARK: - Failures

    @Test("A server that can't be reached fails every browse as a network error", arguments: [URLError.Code.cannotConnectToHost, .timedOut])
    func unreachable(code: URLError.Code) async throws {
        let den = Self.films()
        let (library, _) = await Self.library(den)
        let heat = ItemID(rawValue: den.itemID(of: "Heat"))
        den.goOffline(failingWith: code)

        await expectAppError(.network(URLError(code))) { try await library.collections() }
        await expectAppError(.network(URLError(code))) { try await library.continueWatching() }
        await expectAppError(.network(URLError(code))) { try await library.search("heat", scope: .all) }
        await expectAppError(.network(URLError(code))) { try await library.setFavorite(itemID: heat, isFavorite: true) }
        await expectAppError(.network(URLError(code))) { try await library.setPlayed(itemID: heat, isPlayed: true) }
        await expectAppError(.network(URLError(code))) { try await library.mediaSegments(for: heat) }
    }

    @Test("A token the server rejects signs its session out, from browsing or from playback")
    func rejectedToken() async throws {
        let den = Self.films()
        let stack = JellyfinStack()
        let session = den.session(signedInAs: Self.ana)
        let library = await stack.library(session)
        let player = await stack.player(session)
        let heat = ItemID(rawValue: den.itemID(of: "Heat"))
        den.revokeAllTokens()

        await expectAppError(.auth(.tokenInvalidated)) { try await library.collections() }
        await expectAppError(.auth(.tokenInvalidated)) {
            try await player.resolve(item: heat, capabilities: .phone, startTime: nil)
        }
        #expect(stack.rejected.map(\.accessToken) == [session.accessToken, session.accessToken])
    }

    @Test("A refusal that isn't Jellyfin rejecting the token keeps the session",
          arguments: [(401, "Basic realm=\"gateway\""), (403, nil), (500, nil), (502, nil)] as [(Int, String?)])
    func otherRefusals(status: Int, challenge: String?) async throws {
        let den = Self.films()
        let (library, stack) = await Self.library(den)
        den.fail(.libraryList, status: status, challenge: challenge)

        await expectAppError(.server(statusCode: status, message: nil)) { try await library.collections() }
        #expect(stack.rejected.isEmpty)
    }

    @Test("A browse cancelled before it runs never goes out, and one cancelled while it runs ends without waiting for the server")
    func cancelled() async throws {
        let den = Self.films()
        let (library, _) = await Self.library(den)

        let early = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.collections()
        }
        await #expect(throws: CancellationError.self) { try await early.value }
        #expect(den.requests(to: "/UserViews").isEmpty)
        den.holdResponses(to: .libraryList)
        let held = Task { try await library.collections() }
        await untilSettled { den.heldResponseCount == 1 }
        held.cancel()

        await #expect(throws: CancellationError.self) { try await held.value }
        den.releaseResponses()
    }

    @Test("A server keeps one library while its token lives, and a new token gets a fresh one")
    func oneLibraryPerToken() async throws {
        let den = Self.films()
        let stack = JellyfinStack()
        let session = den.session(signedInAs: Self.ana)

        let first = await stack.library(session)
        let again = await stack.library(session)
        let rotated = await stack.library(den.session(signedInAs: Self.ana))

        #expect(first === again)
        #expect(first !== rotated)
    }
}
