import Foundation
import ImageIO
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxJellyfin
import Testing

/// A WebDAV server, from Add Server to playback, on the real `AppModel` with the WebDAV server
/// answering over the stub HTTP transport.
@MainActor
@Suite("WebDAV", .timeLimit(.minutes(1)))
struct WebDAVScenarios {
    private static let line = Data("1\n00:00:01,000 --> 00:00:02,000\nHello.\n".utf8)

    private static func saved(_ dav: FakeWebDAVServer, folders: [String] = ["Movies"]) -> WebDAVServerData {
        WebDAVServerData(address: dav.address, username: dav.username, folders: folders)
    }

    private static func host(_ dav: FakeWebDAVServer) throws -> String {
        try #require(dav.address.host())
    }

    @Test("In Add Server I can choose WebDAV, sign in, and pick which of its top-level folders become library entries")
    func addingAServerPicksFolders() async throws {
        let dav = FakeWebDAVServer()
        ["Movies", "Shows", "Music"].forEach { dav.addFolder($0) }
        dav.addFile("readme.txt", contents: Data("hi".utf8))
        let world = try await AppWorld.launch()
        let add = world.app.makeWebDAVAddServer()

        add.address = dav.address.absoluteString
        add.username = "viewer"
        add.password = "viewer-pass"
        add.connect()
        try await world.until { add.showFolderSelector }

        #expect(add.discoveredFolders.map(\.name) == ["Movies", "Music", "Shows"])
        add.toggleFolder("Shows")
        add.toggleFolder("Movies")
        #expect(await add.save())
        #expect(world.app.router.destination == .home)
        let host = try Self.host(dav)
        try await world.until { world.webDAVLibraries == ["\(host)/Movies", "\(host)/Shows"] }
    }

    @Test("In a WebDAV server's settings I can change which folders are picked")
    func settingsChangeThePickedFolders() async throws {
        let dav = FakeWebDAVServer()
        ["Movies", "Shows"].forEach { dav.addFolder($0) }
        let data = Self.saved(dav)
        let world = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")])
        let ref = AppWorld.webDAVRef(data)
        let settings = world.app.makeFileServerSettings(id: ref.id, data: ref.data)

        await settings.loadShares()
        #expect(settings.loadState == .loaded([
            OfferedShare(name: "Movies", comment: ""), OfferedShare(name: "Shows", comment: ""),
        ]))
        #expect(settings.enabledShares == ["Movies"])
        settings.toggle("Shows")

        let host = try Self.host(dav)
        try await world.until { world.webDAVLibraries == ["\(host)/Movies", "\(host)/Shows"] }
    }

    @Test("A wrong password shows a sign-in error and saves nothing, and an address that is not a WebDAV server says so and saves nothing")
    func failedSignInSavesNothing() async throws {
        let dav = FakeWebDAVServer()
        dav.addFolder("Movies")
        let world = try await AppWorld.launch()
        let add = world.app.makeWebDAVAddServer()
        let host = try Self.host(dav)

        add.address = dav.address.absoluteString
        add.username = "viewer"
        add.password = "wrong"
        add.connect()
        try await world.until { !add.isConnecting }
        #expect(add.connectionError == "\(host) rejected that user name or password.")
        #expect(!add.showFolderSelector)

        dav.failRequests(with: StubHTTPTransport.Reply(
            status: 200, headers: ["Content-Type": "text/html"], body: Data("<html><body>Router</body></html>".utf8)))
        add.password = "viewer-pass"
        add.connect()
        try await world.until { !add.isConnecting }
        #expect(add.connectionError == "\(host) isn't a WebDAV server. Check the address.")
        #expect(!add.showFolderSelector)

        #expect(world.webDAVLibraries == [])
        #expect(await world.app.services.serverStore.servers.isEmpty)
        #expect(world.app.router.destination == .login)
    }

    @Test("An address the server refuses for another reason says why, and saves nothing",
          arguments: [
            (StubHTTPTransport.Reply(status: 403, body: Data()), "accepted the sign-in but denied access for this account."),
            (StubHTTPTransport.Reply(status: 404, body: Data()), "There's no folder at that address on"),
            (StubHTTPTransport.Reply(status: 405, body: Data()), "isn't a WebDAV server. Check the address."),
            (StubHTTPTransport.Reply(
                status: 401, headers: ["WWW-Authenticate": #"Digest realm="WebDAV", nonce="1""#], body: Data()),
             "asks for Digest sign-in, which Parallax doesn't support."),
          ])
    func otherRefusalsSayWhy(_ reply: StubHTTPTransport.Reply, _ message: String) async throws {
        let dav = FakeWebDAVServer()
        dav.addFolder("Movies")
        dav.failRequests(with: reply)
        let world = try await AppWorld.launch()
        let add = world.app.makeWebDAVAddServer()

        add.address = dav.address.absoluteString
        add.username = "viewer"
        add.password = "viewer-pass"
        add.connect()
        try await world.until { !add.isConnecting }

        #expect(add.connectionError?.contains(message) == true, "\(add.connectionError ?? "no error")")
        #expect(!add.showFolderSelector)
        #expect(await world.app.services.serverStore.servers.isEmpty)
    }

    @Test("Tapping a WebDAV file plays it: one AVPlayer can play is played as it is, and one it cannot goes through the bridge")
    func tappingAFilePlaysIt() async throws {
        let dav = FakeWebDAVServer()
        let data = Self.saved(dav)
        let world = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")])
        let ref = AppWorld.webDAVRef(data)

        try await world.playWebDAVFilm(named: "Heat.mp4", on: dav, ref: ref)
        try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.url.lastPathComponent == "Heat.mp4")
        try await world.closePlayerAndSlideOut()

        let mkv = try Data(contentsOf: try #require(
            Bundle.module.url(forResource: "Fixtures/text-subtitles-short", withExtension: "mkv")))
        try await world.playWebDAVFilm(named: "Ran.mkv", contents: mkv, on: dav, ref: ref)
        try await world.openPlayer()
        try await world.engineFetchesTheWholeFilm()
    }

    @Test("A folder where no entry has a created date is ordered by modified date, and its sort reads Date Modified")
    func folderWithoutCreatedDatesSortsByModified() async throws {
        let dav = FakeWebDAVServer(dialect: .nginx)
        let day: TimeInterval = 86_400
        let start = Date(timeIntervalSince1970: 1_704_067_200)
        dav.addFile("Movies/Alpha.mp4", contents: AppWorld.mp4Bytes, modified: start)
        dav.addFile("Movies/Mid.mp4", contents: AppWorld.mp4Bytes, modified: start + 60 * day)
        dav.addFile("Movies/Omega.mp4", contents: AppWorld.mp4Bytes, modified: start + 150 * day)
        let data = Self.saved(dav)
        let world = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")])

        let level = await world.openFileFolder(AppWorld.webDAVRef(data), share: "Movies")
        try await world.until { level.media.count == 3 }

        #expect(level.sortField == .dateModified)
        #expect(level.sortDirection == .descending)
        #expect(level.media.map(\.displayTitle) == ["Omega", "Mid", "Alpha"])
    }

    @Test("A WebDAV file I stopped partway offers to resume, a subtitle file beside it is offered, and its tile shows the image beside it or a frame")
    func resumeSidecarsAndArtworkWork() async throws {
        let dav = FakeWebDAVServer()
        let data = Self.saved(dav)
        let ref = AppWorld.webDAVRef(data)
        let world = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")])

        try await world.playWebDAVFilm(beside: ["Heat.en.srt": Self.line], on: dav, ref: ref)
        let player = try await world.openPlayer()
        #expect(player.availableSubtitleTracks.map(\.languageCode) == ["en"])
        #expect(world.engine.loadedAssets.last?.startTime == nil)
        try await world.streamIsReady(duration: .seconds(7200))
        try await world.streamPlays(at: .seconds(1800), of: .seconds(7200))
        try await world.closePlayerAndSlideOut()

        try await world.playWebDAVFilm(on: dav, ref: ref)
        try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.startTime == .seconds(1800))
        try await world.closePlayerAndSlideOut()

        dav.addFile("Movies/Heat.mp4", contents: try AppWorld.film())
        dav.addFile("Movies/Ran.mp4", contents: AppWorld.mp4Bytes)
        dav.addFile("Movies/Ran-poster.jpg", contents: TestFrames.scene)
        let level = await world.openFileFolder(ref, share: "Movies")
        try await world.until { level.media.count == 2 }
        let heat = try #require(level.media.first { $0.displayTitle == "Heat" })
        let ran = try #require(level.media.first { $0.displayTitle == "Ran" })
        let provider = world.app.services.mediaArtworkProvider

        let poster = await provider.artwork(for: ran, ref: ref, sidecar: try #require(level.artwork[ran.id]))
        guard case .local(let posterURL) = poster.source else {
            Issue.record("poster \(poster.source)")
            return
        }
        let image = try #require(CGImageSourceCreateWithURL(posterURL as CFURL, nil))
        #expect(CGImageSourceCreateImageAtIndex(image, 0, nil)?.width == 320, "the poster beside Ran, re-encoded")
        #expect(!dav.requests.contains { $0.path.hasSuffix("/Ran.mp4") && $0.method == "GET" })

        #expect(level.artwork[heat.id] == nil)
        let frame = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        #expect(frame.duration == AppWorld.filmLength)
    }

    @Test("When the server later refuses the saved password, I am asked for the password again")
    func refusedPasswordAsksAgain() async throws {
        let dav = FakeWebDAVServer()
        dav.addFolder("Movies/Noir")
        let data = Self.saved(dav)
        let ref = AppWorld.webDAVRef(data)
        let world = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")])
        dav.setPassword("changed-pass")

        let level = await world.openFileFolder(ref, share: "Movies")
        try await world.until { !level.isLoading }
        guard case .failed(let failure) = level.listing else {
            Issue.record("listing \(level.listing)")
            return
        }
        #expect(failure.isSignInRefusal)

        var recovered = false
        let recovery = world.app.makePasswordRecovery(id: ref.id, data: ref.data) { recovered = true }
        recovery.password = "changed-pass"
        recovery.submit()
        try await world.until { !recovery.isVerifying }
        #expect(recovered)
        await level.reopenAfterPasswordRecovery()
        try await world.until { level.folders.map(\.name) == ["Noir"] }
    }

    @Test("Removing a WebDAV server removes it from the list, deletes its password, and deletes its thumbnails")
    func removingAServerDeletesItsTraces() async throws {
        let dav = FakeWebDAVServer()
        dav.addFile("Movies/Heat.mp4", contents: try AppWorld.film())
        let data = Self.saved(dav)
        let ref = AppWorld.webDAVRef(data)
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")], savedWebDAV: [(data, "viewer-pass")])
        world.nas.setFolder([FileEntry(name: "Heat.mp4", isDirectory: false, size: 4096, modifiedAt: nil)], share: "Media")
        world.nas.setContents(try AppWorld.film())
        let provider = world.app.services.mediaArtworkProvider

        let smbLevel = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { smbLevel.media.count == 1 }
        _ = await provider.artwork(for: smbLevel.media[0], ref: AppWorld.smbRef, sidecar: nil)
        let smbThumbnails = world.thumbnailFiles
        let davLevel = await world.openFileFolder(ref, share: "Movies")
        try await world.until { davLevel.media.count == 1 }
        let davFrame = await provider.artwork(for: davLevel.media[0], ref: ref, sidecar: nil)
        #expect(smbThumbnails != [])
        #expect(davFrame.duration == AppWorld.filmLength)
        #expect(world.thumbnailFiles.count > smbThumbnails.count)

        await world.app.makeFileServerSettings(id: ref.id, data: ref.data).remove()

        try await world.until { world.webDAVLibraries == [] }
        await #expect(throws: (any Error).self) { try await world.app.services.serverStore.fileServerPassword(for: ref.id) }
        #expect(world.thumbnailFiles == smbThumbnails)
        #expect(world.app.router.destination == .home)
    }

    @Test("An HTTPS server whose certificate the device does not trust fails with a message that names the certificate")
    func untrustedCertificateIsNamed() async throws {
        let dav = FakeWebDAVServer()
        dav.addFolder("Movies/Noir")
        let data = Self.saved(dav)
        let world = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")])
        dav.failRequests(with: .failure(.serverCertificateUntrusted))

        let add = world.app.makeWebDAVAddServer()
        add.address = dav.address.absoluteString
        add.username = "viewer"
        add.password = "viewer-pass"
        add.connect()
        try await world.until { !add.isConnecting }
        #expect(add.connectionError == "\(try Self.host(dav))'s certificate isn't trusted by this device.")

        let level = await world.openFileFolder(AppWorld.webDAVRef(data), share: "Movies")
        try await world.until { !level.isLoading }
        guard case .failed(let failure) = level.listing else {
            Issue.record("listing \(level.listing)")
            return
        }
        #expect(failure.message == "The server's certificate isn't trusted by this device.")
        #expect(failure.explainsItself)
        #expect(!failure.isSignInRefusal)

        let ref = AppWorld.webDAVRef(data)
        let settings = world.app.makeFileServerSettings(id: ref.id, data: ref.data)
        await settings.loadShares()
        #expect(settings.loadState == .failed(
            "The server's certificate isn't trusted by this device.", offersPasswordRecovery: false))
    }
}
