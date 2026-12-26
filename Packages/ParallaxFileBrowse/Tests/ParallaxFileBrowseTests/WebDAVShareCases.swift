import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import Testing

/// What a WebDAV folder does, entered where ParallaxFeatures enters. The server is the HTTP edge,
/// answering with responses saved from real servers.
@Suite("A WebDAV folder", .timeLimit(.minutes(1)))
struct WebDAVShareCases {
    /// A server whose answers to the two listings were saved from it.
    enum SavedServer: String, CaseIterable, Sendable {
        case apache, nginx, rclone, nextcloud

        var root: String {
            switch self {
            case .apache: "/dav/"
            case .nginx, .rclone: "/"
            case .nextcloud: "/remote.php/dav/files/parallax/"
            }
        }

        var folders: Set<String> {
            self == .nextcloud
                ? ["Documents", "Photos", "Templates", "Movies", "Shows", "Music"]
                : ["Movies", "Shows", "Music"]
        }

        /// Only Apache keeps a creation date; nginx leaves it out, rclone sends it as missing, and
        /// Nextcloud sends the Unix epoch.
        var keepsCreatedDates: Bool { self == .apache }

        func saved(_ listing: String) throws -> Data {
            let url = try #require(Bundle.module.url(
                forResource: "\(rawValue)-\(listing)", withExtension: "xml", subdirectory: "Fixtures/WebDAV"))
            return try Data(contentsOf: url)
        }
    }

    private static let byName = BrowseSort(field: .name, direction: .ascending)

    private static func bytes(_ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0) })
    }

    @Test("Opening the server shows its folders above its media files, sorted and filtered as an SMB share is",
          arguments: SavedServer.allCases)
    func folderListsLikeAShare(_ saved: SavedServer) async throws {
        let server = FakeWebDAVServer(dialect: .init(root: saved.root, uppercaseHex: true, sendsCreatedDates: true))
        server.replay(listingOf: "", with: try saved.saved("root"))
        server.replay(listingOf: "Movies", with: try saved.saved("movies"))
        let connections = WebDAVConnections(configuration: FakeWebDAVServer.configuration)

        let folders = try await connections.folders(server.account())
        let listing = try await FileSource(share: connections.share(server.account(), folder: "Movies"))
            .browse(in: "", sort: Self.byName)

        #expect(Set(folders) == saved.folders)
        #expect(folders.count == saved.folders.count)
        #expect(listing.folders.map(\.name) == ["Action Films", "Archive"])
        #expect(listing.folders.allSatisfy { $0.isDirectory })
        let films = listing.media.compactMap { if case .movie(let film) = $0 { film } else { nil } }
        #expect(films.map(\.title) == ["100% Real", "Big Buck Bunny", "Episode #1?", "日本語の映画"])
        let bunny = try #require(films.first { $0.title == "Big Buck Bunny" })
        #expect(bunny.id == FileSource.itemID(share: "Movies", path: "Big Buck Bunny.mkv"))
        #expect(bunny.size == 4096)
        #expect(bunny.dateAdded == Date(timeIntervalSince1970: 1_705_336_200))
        #expect(listing.artwork[bunny.id]?.name == "Big Buck Bunny.jpg")
        #expect(listing.folders.allSatisfy { ($0.createdAt != nil) == saved.keepsCreatedDates })
    }

    /// nginx keeps no creation date, so newest-created can only mean newest-modified there.
    @Test("A folder on a server that keeps no created dates, browsed newest-created first, is ordered newest-modified first")
    func noCreatedDatesOrdersByModified() async throws {
        let server = FakeWebDAVServer(dialect: .nginx)
        let day: TimeInterval = 86_400
        let start = Date(timeIntervalSince1970: 1_705_336_200)
        server.addFolder("Movies/Archive", modified: start)
        server.addFolder("Movies/Zebra", modified: start + day)
        server.addFile("Movies/Alien.mkv", contents: Self.bytes(10), modified: start)
        server.addFile("Movies/Brazil.mkv", contents: Self.bytes(10), modified: start + 2 * day)
        server.addFile("Movies/Casablanca.mkv", contents: Self.bytes(10), modified: start + day)
        let connections = WebDAVConnections(configuration: FakeWebDAVServer.configuration)

        let listing = try await FileSource(share: connections.share(server.account(), folder: "Movies"))
            .browse(in: "", sort: .default)

        #expect(listing.sort == BrowseSort(field: .dateModified, direction: .descending))
        #expect(listing.folders.map(\.name) == ["Zebra", "Archive"])
        let films = listing.media.compactMap { if case .movie(let film) = $0 { film.title } else { nil } }
        #expect(films == ["Brazil", "Casablanca", "Alien"])
    }

    @Test("A file or folder whose name has a space, #, ?, %, : or non-Latin letters opens and plays",
          arguments: [FakeWebDAVServer.Dialect.apache, .nginx])
    func awkwardNamesOpen(_ dialect: FakeWebDAVServer.Dialect) async throws {
        let server = FakeWebDAVServer(dialect: dialect)
        let film = Self.bytes(5000)
        server.addFile("Films: Séries #2/Season #1?/100% 日本語 ; a+b.mkv", contents: film)
        let connections = WebDAVConnections(configuration: FakeWebDAVServer.configuration)
        let share = connections.share(server.account(), folder: "Films: Séries #2")

        let top = try await FileSource(share: share).browse(in: "")
        #expect(top.folders.map(\.name) == ["Season #1?"])
        let inside = try await FileSource(share: share).browse(in: "Season #1?")
        let item = try #require(inside.media.first)
        let (folder, path) = try #require(FileSource.decodeItemID(item.id))
        #expect(folder == "Films: Séries #2")
        #expect(path == "Season #1?/100% 日本語 ; a+b.mkv")

        let file = share.open(path)
        let size = try await file.fileSize
        let tail = try await file.read(offset: 4000, length: 2000)
        #expect(size == 5000)
        #expect(tail == film.subdata(in: 4000..<5000))
        await file.close()
    }

    @Test("A server that ignores range requests and sends the whole file fails the file with a message that the server cannot seek")
    func serverThatCannotSeekFailsTheFile() async throws {
        let server = FakeWebDAVServer()
        server.addFile("Movies/Film.mkv", contents: Self.bytes(100_000))
        server.answerRanges(.ignored)
        let file = WebDAVConnections(configuration: FakeWebDAVServer.configuration)
            .share(server.account(), folder: "Movies").open("Film.mkv")

        do {
            _ = try await file.read(offset: 65_536, length: 4096)
            Issue.record("a read past the start of a server that cannot seek returned bytes")
        } catch {
            let failure = FileSource.mapReadError(error, share: "Movies", path: "Film.mkv")
            guard case .source(.cannotSeek) = failure else {
                Issue.record("a server that cannot seek failed as \(error)")
                return
            }
            #expect(failure.userMessage == "This server can’t send part of a file, so its videos can’t play.")
        }
        await file.close()

        server.addFile("Movies/Film.en.srt", contents: Self.bytes(300))
        let subtitle = WebDAVConnections(configuration: FakeWebDAVServer.configuration)
            .share(server.account(), folder: "Movies").open("Film.en.srt")
        #expect(try await subtitle.read(offset: 0, length: 4096) == Self.bytes(300), "a small file sent whole is still read")
        await subtitle.close()
    }

    @Test("A server that answers HEAD without a length still gives the file's size, and the file plays")
    func sizeWithoutAHeadLength() async throws {
        let server = FakeWebDAVServer()
        let film = Self.bytes(5000)
        server.addFile("Movies/Film.mkv", contents: film)
        server.leaveLengthOffHEAD()
        let file = WebDAVConnections(configuration: FakeWebDAVServer.configuration)
            .share(server.account(), folder: "Movies").open("Film.mkv")

        #expect(try await file.fileSize == 5000)
        #expect(try await file.read(offset: 4096, length: 1000) == film.subdata(in: 4096..<5000))
        await file.close()
    }

    @Test("A server that answers a range with other bytes, or as past the end inside the file, fails the read as a server that cannot seek",
          arguments: [FakeWebDAVServer.Ranges.fromTheStart, .pastTheEnd])
    func misansweredRangeFailsTheRead(_ ranges: FakeWebDAVServer.Ranges) async throws {
        let server = FakeWebDAVServer()
        server.addFile("Movies/Film.mkv", contents: Self.bytes(100_000))
        server.answerRanges(ranges)
        let file = WebDAVConnections(configuration: FakeWebDAVServer.configuration)
            .share(server.account(), folder: "Movies").open("Film.mkv")

        _ = try await file.fileSize
        await #expect(throws: FileShareError.cannotSeek) {
            try await file.read(offset: 65_536, length: 4096)
        }
        await file.close()
    }

    @Test("A server open to anyone is browsed with an empty username and password, and is sent no sign-in")
    func openServerIsSentNoSignIn() async throws {
        let server = FakeWebDAVServer()
        server.addFolder("Movies")
        server.allowAnonymous()
        let anyone = WebDAVAccount(address: server.address, username: "", password: "")

        #expect(try await WebDAVConnections(configuration: FakeWebDAVServer.configuration).folders(anyone) == ["Movies"])
        #expect(server.requests.allSatisfy { $0.headers["Authorization"] == nil })
    }

    @Test("A read whose caller was cancelled before it began ends as cancelled")
    func readCancelledBeforeItBeginsEnds() async throws {
        let server = FakeWebDAVServer()
        server.addFile("Movies/Film.mkv", contents: Self.bytes(10))
        let file = WebDAVConnections(configuration: FakeWebDAVServer.configuration)
            .share(server.account(), folder: "Movies").open("Film.mkv")

        let read = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await file.read(offset: 0, length: 10)
        }
        await #expect(throws: CancellationError.self) { try await read.value }
        await file.close()
    }

    @Test("A listing written as a proxy or an unusual server writes it lists the folder's own entries once")
    func unusualListingsListTheFolderOnce() async throws {
        let server = FakeWebDAVServer()
        // A proxy that strips /dav from the hrefs, one href as a whole URL, a 404 propstat that
        // carries a value, and an entry from below the folder that a server ignoring Depth sent.
        let body = #"""
            <?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">\#
            <D:response><D:href>/Movies/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype>\#
            </D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>\#
            <D:response><D:href>https://proxy.example/Movies/Heat.mkv</D:href><D:propstat><D:prop><D:resourcetype/>\#
            <D:getcontentlength>4096</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>\#
            <D:propstat><D:prop><D:creationdate>2024-01-15T16:30:00Z</D:creationdate></D:prop>\#
            <D:status>HTTP/1.1 404 Not Found</D:status></D:propstat></D:response>\#
            <D:response><D:href>/Movies/Extras/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/>\#
            </D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>\#
            <D:response><D:href>/Movies/Extras/Deep.mkv</D:href><D:propstat><D:prop><D:resourcetype/>\#
            <D:getcontentlength>10</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>\#
            </D:multistatus>
            """#
        server.replay(listingOf: "Movies", with: Data(body.utf8))
        let share = WebDAVConnections(configuration: FakeWebDAVServer.configuration)
            .share(server.account(), folder: "Movies")

        let entries = try await share.list("")

        #expect(entries.map(\.name).sorted() == ["Extras", "Heat.mkv"])
        let heat = try #require(entries.first { $0.name == "Heat.mkv" })
        #expect(heat.size == 4096)
        #expect(heat.createdAt == nil, "a value in a 404 propstat is not the entry's")
    }

    @Test("A server that forces https or redirects keeps the sign-in on its own host, and another host never gets the password")
    func redirectsKeepTheSignInOnlyOnTheSameHost() async throws {
        let server = FakeWebDAVServer()
        server.addFile("Movies/Heat.mkv", contents: Self.bytes(10))
        server.upgradePlainHTTP()
        let connections = WebDAVConnections(configuration: FakeWebDAVServer.configuration)
        var plain = try #require(URLComponents(url: server.address, resolvingAgainstBaseURL: false))
        plain.scheme = "http"
        let overHTTP = WebDAVAccount(address: try #require(plain.url), username: "viewer", password: "viewer-pass")
        #expect(try await connections.share(overHTTP, folder: "Movies").list("").map(\.name) == ["Heat.mkv"])

        // The same server, once with its default port written out and once without.
        for (scheme, typed, answered) in [("https", nil, 443), ("https", 443, nil), ("http", nil, 80)] as [(String, Int?, Int?)] {
            let server = FakeWebDAVServer()
            server.addFile("Movies/Heat.mkv", contents: Self.bytes(10))
            server.redirectOnce(toPort: answered)
            var address = try #require(URLComponents(url: server.address, resolvingAgainstBaseURL: false))
            address.scheme = scheme
            address.port = typed
            let account = WebDAVAccount(address: try #require(address.url), username: "viewer", password: "viewer-pass")
            #expect(try await connections.share(account, folder: "Movies").list("").map(\.name) == ["Heat.mkv"])
        }

        let elsewhere = FakeWebDAVServer()
        elsewhere.addFolder("Movies")
        let moving = FakeWebDAVServer()
        moving.redirectEverything(to: elsewhere)
        await #expect(throws: FileShareError.signInRefused) {
            try await connections.share(moving.account(), folder: "Movies").list("")
        }
        #expect(!elsewhere.requests.isEmpty)
        #expect(elsewhere.requests.allSatisfy { $0.headers["Authorization"] == nil })
    }

    @Test("A server that asks for a sign-in other than Basic fails as an unsupported sign-in that names it, not a wrong password",
          arguments: [(#"Digest realm="WebDAV", nonce="1", qop="auth""#, "Digest"), ("Negotiate, NTLM", "Negotiate")])
    func digestServerIsNamed(_ challenge: String, _ scheme: String) async throws {
        let server = FakeWebDAVServer()
        server.addFolder("Movies")
        server.challenge(with: challenge)

        await #expect(throws: FileShareError.unsupportedSignIn(scheme: scheme)) {
            try await WebDAVConnections(configuration: FakeWebDAVServer.configuration).folders(server.account())
        }
    }
}
