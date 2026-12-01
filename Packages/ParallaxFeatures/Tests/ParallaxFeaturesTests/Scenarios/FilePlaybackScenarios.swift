import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// How a tapped file on a file server reaches the player, or the error the player shows instead.
@MainActor
@Suite("File playback", .timeLimit(.minutes(1)))
struct FilePlaybackScenarios {
    @Test("A tapped film plays under its file name from a local address that carries no password")
    func playsWithoutItsPassword() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()

        let player = try await world.openPlayer()

        #expect(player.title == "Heat")

        let url = try #require(world.engine.loadedAssets.last?.url)
        #expect(url.scheme == "http")
        #expect(url.lastPathComponent == "Heat.mp4")
        #expect(!url.absoluteString.contains("hunter2"))
        #expect(!url.absoluteString.contains("ana"))
    }

    @Test("A guest server, saved with an empty password, plays")
    func guestServerPlays() async throws {
        let guest = SMBServerData(host: "nas.local", username: "", domain: "WORKGROUP", shares: ["Media"])
        let world = try await AppWorld.launch(savedSMB: [(guest, "")])
        try await world.playSMBFilm(on: makeSMBRef(guest))

        try await world.openPlayer()

        #expect(world.engine.loadedAssets.last?.url.lastPathComponent == "Heat.mp4")
    }

    @Test("A file the player cannot play shows why, and no engine is built",
          arguments: [
              (ISOBMFFFixtures.ftyp() + ISOBMFFFixtures.box("mdat", Data(count: 64)), AppError.playback(.incompleteFile)),
              (AppWorld.mkvBytes, .playback(.unsupportedFormat(reason: "unreadable: unreadableContainer(code: -1094995529)"))),
              (Data(repeating: 0x5A, count: 64), .playback(.unsupportedFormat(reason: "container: unknown"))),
          ])
    func unplayableFileShowsWhy(contents: Data, expected: AppError) async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(contents: contents)

        let player = try await world.openPlayerToItsError()

        guard case .failed(let error) = player.phase else {
            Issue.record("phase \(player.phase)")
            return
        }
        #expect(error.diagnosticDescription == expected.diagnosticDescription)
        #expect(world.engines.count == 0)
    }

    @Test("A file that cannot be read, or vanished since the folder was listed, shows the share's error",
          arguments: [(FileShareError.connectionLost, AppError.source(.connectionLost)), (.notFound, .source(.notFound))])
    func unreadableFileShowsTheShareError(failure: FileShareError, expected: AppError) async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        world.nas.setFileSizeOutcome(.fails(failure))

        let player = try await world.openPlayerToItsError()

        guard case .failed(let error) = player.phase else {
            Issue.record("phase \(player.phase)")
            return
        }
        #expect(error.diagnosticDescription == expected.diagnosticDescription)
    }

    @Test("A played film's connection is closed with the player, while every other connection is kept for the next request")
    func playedFilmClosesItsConnection() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        let folder = try await Self.listHeat(in: world)
        folder.play(try #require(folder.media.first))
        try await world.openPlayer()

        try await world.closePlayerAndSlideOut()

        #expect(world.nas.openConnections == world.nas.signIns - 1)
    }

    @Test("A player closed while its film is still being looked up leaves no file open on the share, holds no connection, and builds no engine")
    func closedDuringLookupLeavesNothingOpen() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        let folder = try await Self.listHeat(in: world)
        await world.nas.fileGate.close()
        folder.play(try #require(folder.media.first))
        let opening = Task { try? await world.openPlayer() }
        await world.nas.fileGate.awaitArrivals(1)

        let session = world.dismissPlayer()
        opening.cancel()
        await world.nas.fileGate.open()
        await session.value

        try await world.until { () async in world.nas.openFiles == 0 }
        await world.app.makeDiagnostics().flushSMBConnections()
        #expect(world.nas.openConnections == 0)
        #expect(world.engines.count == 0)
    }

    @Test("A player closed while Try again is looking its film up again leaves no file open on the share and holds no connection")
    func closedDuringARetrysLookupLeavesNothingOpen() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        let folder = try await Self.listHeat(in: world)
        world.nas.setFileSizeOutcome(.fails(FileShareError.notFound))
        folder.play(try #require(folder.media.first))
        let player = try await world.openPlayerToItsError()
        world.nas.setFileSizeOutcome(.fromContents)
        await world.nas.fileGate.close()
        let arrived = await world.nas.fileGate.arrivalCount
        let retrying = Task { await player.retry() }
        await world.nas.fileGate.awaitArrivals(arrived + 1)

        let session = world.dismissPlayer()
        await world.nas.fileGate.open()
        await session.value
        await retrying.value

        try await world.until { () async in world.nas.openFiles == 0 }
        await world.app.makeDiagnostics().flushSMBConnections()
        #expect(world.nas.openConnections == 0)
        #expect(world.engines.count == 0)
    }

    @Test("A film whose server lost its saved password since the folder was listed asks for it, and never signs in as a guest")
    func lostPasswordIsNotAGuest() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        let folder = try await Self.listHeat(in: world)
        world.loseSMBPassword(of: AppWorld.smbRef)

        folder.play(try #require(folder.media.first))
        let player = try await world.openPlayerToItsError()

        guard case .failed(.auth(.credentialUnavailable)) = player.phase else {
            Issue.record("phase \(player.phase)")
            return
        }
        #expect(world.engines.count == 0)
    }

    private static func listHeat(in world: AppWorld) async throws -> FileBrowseViewModel {
        world.nas.setFolder([FileEntry(name: "Heat.mp4", isDirectory: false, size: 1, modifiedAt: nil)], share: "Media")
        world.nas.setContents(AppWorld.mp4Bytes)
        let folder = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { !folder.isLoading }
        return folder
    }
}
