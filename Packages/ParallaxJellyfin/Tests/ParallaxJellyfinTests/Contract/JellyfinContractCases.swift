import CoreMedia
import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

/// The same cases against the fake server and a real Jellyfin, so the fake every other case
/// trusts answers as the real one does. The real one runs only when
/// `PARALLAX_JELLYFIN_CONTRACT=1`, because it needs Docker and pulls an image.
@Suite("Jellyfin as a real server answers", .serialized, .timeLimit(.minutes(5)))
struct JellyfinContractCases {
    enum Backing: String, CustomTestStringConvertible, Sendable {
        case fake, real
        var testDescription: String { rawValue }
    }

    static var backings: [Backing] {
        ProcessInfo.processInfo.environment["PARALLAX_JELLYFIN_CONTRACT"] == "1" ? [.fake, .real] : [.fake]
    }

    /// One server, whichever backs it, and what a case needs done on its side.
    struct Server: Sendable {
        let url: URL
        let stack: @Sendable () -> JellyfinStack
        let approveQuickConnect: @Sendable (_ code: String) async throws -> Void
        let revokeTokens: @Sendable (_ deviceID: String) async throws -> Void
        let setArtwork: @Sendable (_ itemID: ItemID) async throws -> Void
        /// A request no Parallax call makes, answered as the server answers it.
        let ask: @Sendable (_ path: String, _ authorization: String?) async throws -> (status: Int, body: String)
    }

    private static func server(_ backing: Backing) async throws -> Server {
        switch backing {
        case .fake:
            let fake = FakeJellyfinServer(name: "Contract")
                .user(JellyfinServer.viewer.username, password: JellyfinServer.viewer.password)
                .library("Films")
                .movie(ContractFilm.title, in: "Films", year: ContractFilm.year, genres: ContractFilm.genres,
                       minutes: ContractFilm.minutes)
                .picture(of: ContractFilm.title, width: ContractFilm.width, height: ContractFilm.height,
                         aspectRatio: ContractFilm.aspectRatio, isAnamorphic: true)
                .library("Shows", of: .shows)
                .series(ContractShow.title, in: "Shows", genres: ContractShow.genres,
                        episodes: [ContractShow.episodes], minutes: ContractShow.minutes)
                .chapters(of: ContractFilm.title, ContractFilm.chapters.map { ($0.name, $0.seconds) })
                .chapterImages(of: ContractFilm.title, ContractFilm.chapters.indices.map { "chapter-\($0)" })
            for title in ContractShow.others { fake.series(title, in: "Shows", episodes: []) }
            return Server(
                url: fake.url,
                stack: { JellyfinStack() },
                approveQuickConnect: { fake.approveQuickConnect(code: $0, as: JellyfinServer.viewer.username) },
                revokeTokens: { _ in fake.revokeAllTokens() },
                setArtwork: { _ in fake.artwork(ContractFilm.title) },
                ask: { try await ask($0, authorization: $1, at: fake.url, over: StubHTTPTransport.configuration) }
            )
        case .real:
            let real = try await JellyfinServer.shared
            return Server(
                url: real.url,
                stack: { JellyfinStack(transport: .ephemeral) },
                approveQuickConnect: { try await real.approveQuickConnect(code: $0) },
                revokeTokens: { try await real.revokeTokens(ofDevice: $0) },
                setArtwork: { try await real.setArtwork(ofItem: $0.rawValue) },
                ask: { try await ask($0, authorization: $1, at: real.url, over: .ephemeral) }
            )
        }
    }

    private static func ask(
        _ path: String, authorization: String?, at url: URL, over transport: URLSessionConfiguration
    ) async throws -> (status: Int, body: String) {
        var request = URLRequest(url: URL(string: url.absoluteString + path)!)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let (body, response) = try await URLSession(configuration: transport).data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: body, as: UTF8.self))
    }

    private static func signIn(_ server: Server, _ stack: JellyfinStack) async throws -> Session {
        try await stack.sessions.signIn(
            server: server.url, username: JellyfinServer.viewer.username, password: JellyfinServer.viewer.password
        )
    }

    private static func film(_ library: LibraryRepository) async throws -> ItemID {
        try await library.item(ContractFilm.title, in: "Films").id
    }

    private static func query(of url: URL) -> [String: String] {
        Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name.lowercased(), $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Signing in

    @Test("The viewer signs in with their password, and a wrong one is refused as bad credentials", arguments: backings)
    func signIn(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()

        let session = try await Self.signIn(server, stack)

        #expect(session.user.name == JellyfinServer.viewer.username)
        await expectAppError(.auth(.invalidCredentials)) {
            try await stack.sessions.signIn(server: server.url, username: JellyfinServer.viewer.username, password: "wrong")
        }
    }

    @Test("Signing out ends the token on the server", arguments: backings)
    func signOut(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)

        try await stack.sessions.signOut(session)

        await expectAppError(.auth(.tokenInvalidated)) { try await server.stack().library(session).collections() }
    }

    @Test("A token the server revoked signs its session out, on the first call after", arguments: backings)
    func revokedToken(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let library = await stack.library(session)
        _ = try await library.collections()

        try await server.revokeTokens(await stack.deviceID)

        await expectAppError(.auth(.tokenInvalidated)) { try await library.collections() }
        #expect(stack.rejected.map(\.id) == [session.id])
    }

    @Test("A token counts in the MediaBrowser header quoted, as Parallax sends it, or bare", arguments: backings)
    func tokenForms(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let token = try await Self.signIn(server, stack).accessToken
        let device = #"MediaBrowser Client="Parallax", Device="Test Device", DeviceId="\#(await stack.deviceID)", Version="1.0""#

        let quoted = try await server.ask("/Users/Me", device + #", Token="\#(token)""#)
        let bare = try await server.ask("/Users/Me", device + ", Token=\(token)")
        let missing = try await server.ask("/Users/Me", device)

        let statuses: [Int] = [quoted.status, bare.status, missing.status]
        #expect(statuses == [200, 200, 401])
    }

    // MARK: - Quick Connect

    @Test("A Quick Connect code the viewer approves signs in on the next poll", arguments: backings)
    func quickConnect(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        var statuses: [QuickConnectStatus] = []

        for await status in await stack.sessions.signInWithQuickConnect(server: server.url) {
            statuses.append(status)
            guard case .polling(let code) = status else { continue }
            #expect(code.count == 6 && code.allSatisfy(\.isNumber))
            try await stack.clock.waitForSleep(dueIn: .seconds(5))
            try await server.approveQuickConnect(code)
            stack.clock.advance(by: .seconds(5))
        }

        guard case .signedIn(let session)? = statuses.last else {
            Issue.record("expected a session, got \(statuses)")
            return
        }
        #expect(session.user.name == JellyfinServer.viewer.username)
    }

    @Test("A poll for a secret the server never issued answers 404 \"Unknown secret\", as Parallax reads as expired", arguments: backings)
    func forgottenCode(backing: Backing) async throws {
        let server = try await Self.server(backing)

        let answer = try await server.ask("/QuickConnect/Connect?secret=\(UUID().uuidString.lowercased())", nil)

        #expect(answer.status == 404)
        #expect(answer.body == "\"Unknown secret\"")
    }

    // MARK: - Browsing

    @Test("The library list names the film library as one of films and the show library as one of shows", arguments: backings)
    func libraries(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let library = await stack.library(try await Self.signIn(server, stack))

        let collections = try await library.collections()

        #expect(collections.map(\.name) == ["Films", "Shows"])
        #expect(collections.map(\.collectionType) == [.movies, .tvShows])
    }

    @Test("The film library lists the film with its year and runtime", arguments: backings)
    func items(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let library = await stack.library(try await Self.signIn(server, stack))

        let item = try await library.item(ContractFilm.title, in: "Films")

        guard case .movie(let film) = item else {
            Issue.record("expected a film, got \(item)")
            return
        }
        #expect(film.year == ContractFilm.year)
        #expect(film.runtime.map { Int($0.components.seconds / 60) } == ContractFilm.minutes)
        #expect(film.hasSubtitles == false)
    }

    @Test("A library by title ignores case and a leading \"The\", \"A\" or \"An\"", arguments: backings)
    func titleOrder(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let library = await stack.library(try await Self.signIn(server, stack))

        let titles = try await library.titles(in: library.collection(named: "Shows"))

        #expect(titles == ["arrival", "The Bell", "An Eel", "A Fog", "Heat", ContractShow.title])
    }

    @Test("A show's season says how many episodes it has", arguments: backings)
    func seasonEpisodeCount(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let library = await stack.library(try await Self.signIn(server, stack))

        let seasons = try await library.seasons(of: library.item(ContractShow.title, in: "Shows").id)

        #expect(seasons.map(\.episodeCount) == [ContractShow.episodes])
    }

    @Test("A season's episode count comes only when it is asked for", arguments: backings)
    func childCountField(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let show = try await stack.library(session).item(ContractShow.title, in: "Shows").id

        let plain = try await server.ask("/Shows/\(show.rawValue)/Seasons?userId=\(session.user.id)",
                                         "MediaBrowser Token=\"\(session.accessToken)\"")

        #expect(try Self.items(in: plain.body).map { $0["ChildCount"] as? Int } == [nil])
    }

    @Test("Favorites list the genres of the starred films and shows, and a genre narrows them to the titles that carry it", arguments: backings)
    func favoriteGenres(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let library = await stack.library(try await Self.signIn(server, stack))

        _ = try await library.setFavorite(itemID: Self.film(library), isFavorite: true)
        let ofTheFilm = try await library.genres(in: .favorites)
        _ = try await library.setFavorite(itemID: library.item(ContractShow.title, in: "Shows").id, isFavorite: true)
        let ofBoth = try await library.genres(in: .favorites)
        let western = try await library.items(in: .favorites, filter: ItemFilter(genres: ["Western"]), sort: .defaultForLibrary, cursor: nil)

        #expect(ofTheFilm == ["Crime", "Drama"])
        #expect(ofBoth == ["Crime", "Drama", "Western"])
        #expect(western.items.map(\.displayTitle) == [ContractShow.title])
    }

    @Test("Asked for favorite genres, the server lists the genres starred themselves, not those of starred titles", arguments: backings)
    func starredGenres(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let library = await stack.library(session)
        _ = try await library.setFavorite(itemID: Self.film(library), isFavorite: true)
        let token = "MediaBrowser Token=\"\(session.accessToken)\""

        let all = try await server.ask("/Genres?userId=\(session.user.id)", token)
        let starred = try await server.ask("/Genres?userId=\(session.user.id)&isFavorite=true", token)

        #expect(try Self.items(in: all.body).compactMap { $0["Name"] as? String }.sorted() == ["Crime", "Drama", "Western"])
        #expect(try Self.items(in: starred.body).isEmpty)
    }

    @Test("A title's genres come only when they are asked for", arguments: backings)
    func genresField(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let films = "/Items?userId=\(session.user.id)&recursive=true&includeItemTypes=Movie"
        let token = "MediaBrowser Token=\"\(session.accessToken)\""

        let plain = try await server.ask(films, token)
        let asked = try await server.ask(films + "&fields=Genres", token)

        #expect(try Self.items(in: plain.body).map { $0["Genres"] as? [String] } == [nil])
        #expect(try Self.items(in: asked.body).map { $0["Genres"] as? [String] } == [ContractFilm.genres])
    }

    private static func items(in body: String) throws -> [[String: Any]] {
        let result = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
        return try #require(result?["Items"] as? [[String: Any]])
    }

    @Test("The film's picture loads through the image pipeline, and the server serves it without a token", arguments: backings)
    func artwork(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        try await server.setArtwork(Self.film(stack.library(session)))
        guard case .movie(let film) = try await stack.library(session).item(ContractFilm.title, in: "Films") else {
            Issue.record("expected a film")
            return
        }
        let ref = try #require(film.imageRef(.primary))

        let picture = await stack.images.imageData(for: ref, session: session)
        let anonymous = try await server.ask("/Items/\(ref.itemID.rawValue)/Images/Primary", nil)

        #expect(picture?.isEmpty == false)
        #expect(anonymous.status == 200)
    }

    @Test("The film's detail carries its chapters in order with image tags, and each chapter image loads without a token", arguments: backings)
    func chapters(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let library = await stack.library(session)
        let id = try await Self.film(library)

        let detail = try await library.detail(for: id)
        guard case .movie(let movie) = detail else {
            Issue.record("expected a movie detail, got \(detail)")
            return
        }
        #expect(movie.chapters.map(\.index) == Array(ContractFilm.chapters.indices))
        #expect(movie.chapters.map(\.name) == ContractFilm.chapters.map(\.name))
        #expect(movie.chapters.map(\.start) == ContractFilm.chapters.map { .seconds($0.seconds) })
        for chapter in movie.chapters {
            let tag = try #require(chapter.imageTag)
            #expect(!tag.rawValue.isEmpty)
            let ref = ImageRef(itemID: id, kind: .chapter(index: chapter.index), tag: tag)
            let picture = await stack.images.imageData(for: ref, session: session)
            let anonymous = try await server.ask("/Items/\(id.rawValue)/Images/Chapter/\(chapter.index)", nil)
            #expect(picture?.isEmpty == false)
            #expect(anonymous.status == 200)
        }
    }

    // MARK: - Playing

    @Test("A device that plays MP4 gets the file itself, which the server streams by range", arguments: backings)
    func directPlay(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let id = try await Self.film(stack.library(session))

        let resolved = try await stack.player(session).resolve(item: id, capabilities: .phone, startTime: nil)

        #expect(resolved.method == .directPlay)
        #expect(resolved.url.path.hasPrefix("/Videos/\(id.rawValue)/stream."))
        #expect(Self.query(of: resolved.url)["apikey"] == session.accessToken)
        var range = URLRequest(url: resolved.url)
        range.setValue("bytes=0-15", forHTTPHeaderField: "Range")
        let transport: URLSessionConfiguration = backing == .fake ? StubHTTPTransport.configuration : .ephemeral
        let (_, response) = try await URLSession(configuration: transport).data(for: range)
        let answer = try #require(response as? HTTPURLResponse)
        #expect(answer.statusCode == 206)
        #expect(answer.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("video/") == true)
    }

    @Test("A film whose pixels are not square reaches the player at the size it is stored at and the shape it is shown at", arguments: backings)
    func anamorphicPicture(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let id = try await Self.film(stack.library(session))

        let resolved = try await stack.player(session).resolve(item: id, capabilities: .phone, startTime: nil)

        let video = try #require(resolved.mediaStreams.first { $0.kind == .video })
        #expect(video.picture == PictureShape(
            stored: CGSize(width: ContractFilm.width, height: ContractFilm.height), aspectRatio: 16.0 / 9))
    }

    @Test("A device that plays no MP4 gets the server's HLS transcode, keyed for this play session", arguments: backings)
    func transcode(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let id = try await Self.film(stack.library(session))
        let noMP4 = DeviceCapabilities(
            avPlayer: AVPlayerSupport(containers: [.ts, .hls], videoCodecs: [.h264], audioCodecs: [.aac]),
            hdr: .none, maxResolution: .uhd4K, maxBitrate: .megabits(120), preferredSubtitleFormats: [.vtt]
        )

        let resolved = try await stack.player(session).resolve(item: id, capabilities: noMP4, startTime: nil)

        let query = Self.query(of: resolved.url)
        #expect(resolved.method == .transcode)
        #expect(resolved.url.path.hasPrefix("/videos/") && resolved.url.path.hasSuffix("/master.m3u8"))
        #expect(query["apikey"] == session.accessToken)
        #expect(query["playsessionid"] == resolved.playSessionID)
        #expect(query["deviceid"] == (await stack.deviceID))
        #expect(resolved.transcodeReasons.contains("ContainerNotSupported"))
    }

    @Test("A transcode's master playlist points to a variant playlist whose segments fetch over HTTP", arguments: backings)
    func transcodeHLSPlaylistsAndSegment(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let player = await stack.player(session)
        let id = try await Self.film(stack.library(session))
        let noMP4 = DeviceCapabilities(
            avPlayer: AVPlayerSupport(containers: [.ts, .hls], videoCodecs: [.h264], audioCodecs: [.aac]),
            hdr: .none, maxResolution: .uhd4K, maxBitrate: .megabits(120), preferredSubtitleFormats: [.vtt]
        )

        let resolved = try await player.resolve(item: id, capabilities: noMP4, startTime: nil)
        let transport: URLSessionConfiguration = backing == .fake ? StubHTTPTransport.configuration : .ephemeral
        let http = URLSession(configuration: transport)

        let (masterData, masterResp) = try await http.data(from: resolved.url)
        #expect((masterResp as? HTTPURLResponse)?.statusCode == 200)
        let master = String(decoding: masterData, as: UTF8.self)
        let variantURL = try #require(HLSResumeTarget.firstVariantURL(in: master, relativeTo: resolved.url))

        let (variantData, variantResp) = try await http.data(from: variantURL)
        #expect((variantResp as? HTTPURLResponse)?.statusCode == 200)
        let variant = String(decoding: variantData, as: UTF8.self)
        let segmentURL = try #require(HLSResumeTarget.segmentURL(in: variant, at: 0, relativeTo: variantURL))

        let (segmentData, segmentResp): (Data, URLResponse)
        do {
            (segmentData, segmentResp) = try await http.data(from: segmentURL)
        } catch {
            await player.stopEncoding(playSessionID: resolved.playSessionID)
            throw error
        }
        await player.stopEncoding(playSessionID: resolved.playSessionID)
        #expect((segmentResp as? HTTPURLResponse)?.statusCode == 200)
        #expect(!segmentData.isEmpty)
    }

    @Test("A progress report moves the film's resume point on the server", arguments: backings)
    func progress(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let library = await stack.library(session)
        let player = await stack.player(session)
        let resolved = try await player.resolve(item: Self.film(library), capabilities: .phone, startTime: nil)

        await player.reportStart(Self.beat(0, of: resolved))
        await player.reportProgress(Self.beat(120, of: resolved))

        let resumed = try await library.continueWatching().first { $0.displayTitle == ContractFilm.title }
        #expect(resumed?.userData.playbackPositionTicks == Int64(120 * PlaybackInfoService.ticksPerSecond))
    }

    @Test("A seek inside the report window moves the resume point at once", arguments: backings)
    func seek(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let library = await stack.library(session)
        let player = await stack.player(session)
        let resolved = try await player.resolve(item: Self.film(library), capabilities: .phone, startTime: nil)

        await player.reportStart(Self.beat(0, of: resolved))
        await player.reportProgress(Self.beat(1, of: resolved))
        stack.clock.advance(by: .seconds(1))
        await player.reportProgress(Self.beat(300, of: resolved))

        let resumed = try await library.continueWatching().first { $0.displayTitle == ContractFilm.title }
        #expect(resumed?.userData.playbackPositionTicks == Int64(300 * PlaybackInfoService.ticksPerSecond))
    }

    /// Where a report leaves a title: what it resumes at, and whether it counts as watched.
    struct Mark: Equatable, CustomStringConvertible {
        let seconds: Int64
        let watched: Bool
        var description: String { "\(seconds) s\(watched ? ", watched" : "")" }
    }

    @Test("A film keeps no resume point in its first 5% or past 90%, where it counts as watched. A title under five minutes keeps none anywhere, and counts as watched past 5%",
          arguments: backings)
    func resumeLimits(backing: Backing) async throws {
        let server = try await Self.server(backing)
        let stack = server.stack()
        let session = try await Self.signIn(server, stack)
        let library = await stack.library(session)
        let player = await stack.player(session)
        let film = try await Self.film(library)
        let season = try #require(try await library.seasons(of: library.item(ContractShow.title, in: "Shows").id).first)
        let episode = try #require(try await library.episodes(of: season.id).first).id

        func mark(_ item: ItemID, reportedAt seconds: Int) async throws -> Mark {
            _ = try await library.setPlayed(itemID: item, isPlayed: false)
            let resolved = try await player.resolve(item: item, capabilities: .phone, startTime: nil)
            await player.reportStart(Self.beat(0, of: resolved))
            await player.reportStopped(Self.beat(seconds, of: resolved))
            let data = switch try await library.detail(for: item) {
            case .movie(let detail): detail.movie.userData
            case .episode(let detail): detail.episode.userData
            case .series, .season: throw MissingFixture(description: "\(item) is no film or episode")
            }
            return Mark(seconds: data.playbackPositionTicks / Int64(PlaybackInfoService.ticksPerSecond), watched: data.played)
        }

        var ofTheFilm: [Mark] = []
        for seconds in [29, 31, 539, 541] { ofTheFilm.append(try await mark(film, reportedAt: seconds)) }
        var ofTheEpisode: [Mark] = []
        for seconds in [11, 13, 120] { ofTheEpisode.append(try await mark(episode, reportedAt: seconds)) }

        #expect(ofTheFilm == [Mark(seconds: 0, watched: false), Mark(seconds: 31, watched: false),
                              Mark(seconds: 539, watched: false), Mark(seconds: 0, watched: true)])
        #expect(ofTheEpisode == [Mark(seconds: 0, watched: false), Mark(seconds: 0, watched: true), Mark(seconds: 0, watched: true)])
    }

    private static func beat(_ seconds: Int, of resolved: ResolvedPlayback) -> ProgressBeat {
        ProgressBeat(
            positionTicks: seconds * PlaybackInfoService.ticksPerSecond,
            isPaused: false,
            method: resolved.method,
            itemID: resolved.itemID,
            mediaSourceID: resolved.mediaSourceID,
            playSessionID: resolved.playSessionID
        )
    }
}
