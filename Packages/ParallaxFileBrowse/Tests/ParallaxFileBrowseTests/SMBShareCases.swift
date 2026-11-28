import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import Testing

/// What a signed-in SMB share does, entered where ParallaxFeatures enters and run against a real
/// Samba server. Only the network between the two (`SMBRelay`) and the clock are the case's.
@Suite("An SMB share")
struct SMBShareCases {
    private struct World {
        let server: SambaServer
        let relay: SMBRelay
        let clock = TestClock()
        let connections: SMBConnections

        init() async throws {
            server = try await SambaServer.shared
            relay = try await SMBRelay.start(upstreamPort: server.port)
            connections = SMBConnections.live(clock: clock)
        }

        func credentials(_ account: SambaServer.Account = SambaServer.viewer, password: String? = nil) -> SMBCredentials {
            SMBCredentials(host: relay.host, username: account.username,
                           password: password ?? account.password, domain: "WORKGROUP")
        }

        func lister(_ account: SambaServer.Account = SambaServer.viewer, password: String? = nil) -> any SMBLister {
            connections.lister(credentials(account, password: password))
        }

        func source(share: String = "Media") -> SMBFileSource {
            SMBFileSource(lister: lister(), host: relay.host, share: share, root: "")
        }

        func reader(_ path: String, share: String = "Media") -> any SMBShareReading {
            connections.reader(SMBConnectionTarget(credentials: credentials(), share: share), path)
        }
    }

    private static func bytes(_ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    }

    // MARK: - Pinned before the rewrite

    // Changed: today only the shares the server marks special (IPC$) are left out, so `Vault$` is listed.
    @Test("When I connect with a correct account, I see the server's shares, without the hidden ones whose names end in $",
          .disabled("Pending: the rewrite hides every share whose name ends in $"))
    func sharesAreListedWithoutHiddenOnes() async throws {
        let world = try await World()
        let shares = try await world.lister().listShares().map(\.name).sorted()
        #expect(shares == ["Backup", "Locked", "Media"])
    }

    @Test("A wrong password fails as a sign-in error, and a folder that is gone fails as not found")
    func signInAndMissingFolderAreToldApart() async throws {
        let world = try await World()
        do {
            _ = try await world.lister(password: "not-the-password").listShares()
            Issue.record("a wrong password listed shares")
        } catch {
            guard case .auth(.invalidCredentials) = SMBFileSource.mapShareListError(error, host: world.relay.host) else {
                Issue.record("a wrong password failed as \(error)")
                return
            }
        }
        do {
            _ = try await world.source().browse(in: "no-such-folder-\(UUID().uuidString)")
            Issue.record("a folder that is gone was browsed")
        } catch {
            guard case .source(.notFound) = SMBFileSource.mapListError(error, share: "Media", path: "gone") else {
                Issue.record("a folder that is gone failed as \(error)")
                return
            }
        }
    }

    // Changed: against Samba, today this fails as a sign-in error (EPERM, "Read from socket failed").
    @Test("A share my account cannot open fails as permission denied",
          .disabled("Pending: today's libsmb2 reports Samba's refusal as a sign-in error"))
    func lockedShareIsPermissionDenied() async throws {
        let world = try await World()
        do {
            _ = try await world.source(share: "Locked").browse(in: "")
            Issue.record("a share the account cannot open was browsed")
        } catch {
            guard case .source(.permissionDenied) = SMBFileSource.mapListError(error, share: "Locked", path: "") else {
                Issue.record("a share the account cannot open failed as \(error)")
                return
            }
        }
    }

    @Test("A folder lists its subfolders and its media files with name, size, modified date and created date. Other files and zero-byte files are left out")
    func folderListsSubfoldersAndMedia() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        try FileManager.default.createDirectory(at: folder.url.appending(path: "Season 1"), withIntermediateDirectories: true)
        try Self.bytes(4096).write(to: folder.url.appending(path: "Film.mkv"))
        try Self.bytes(10).write(to: folder.url.appending(path: "Film.mkv.part"))
        try Data().write(to: folder.url.appending(path: "Stub.mkv"))
        try Self.bytes(10).write(to: folder.url.appending(path: "Film-poster.jpg"))
        let before = Date.now.addingTimeInterval(-120)

        let listing = try await world.source().browse(in: folder.path, sort: SMBBrowseSort(field: .name, direction: .ascending))

        #expect(listing.folders.map(\.name) == ["Season 1"])
        #expect(listing.folders.allSatisfy { $0.isDirectory })
        #expect(listing.media.count == 1)
        #expect(listing.media.first?.id == SMBFileSource.itemID(share: "Media", path: "\(folder.path)/Film.mkv"))
        guard case .movie(let film)? = listing.media.first else {
            Issue.record("the film is not in the listing")
            return
        }
        #expect(film.title == "Film")
        #expect(film.size == 4096)
        let modified = try #require(film.dateAdded)
        #expect(modified > before && modified < Date.now.addingTimeInterval(120))
        let season = try #require(listing.folders.first)
        let created = try #require(season.createdAt)
        #expect(created > before && created < Date.now.addingTimeInterval(120))
        #expect(listing.artwork[film.id]?.name == "Film-poster.jpg")
    }

    // Today the lister returns a connection to the pool after `list` has returned, so nothing a
    // case can see says when the second listing may reuse it. It runs once check-in is part of the call.
    @Test("The second folder I open on a share signs in no second time",
          .disabled("Pending: the rewrite makes check-in part of the listing"))
    func secondFolderReusesTheConnection() async throws {
        let world = try await World()
        let first = try world.server.makeMediaFolder()
        let second = try world.server.makeMediaFolder()
        _ = try await world.source().browse(in: first.path)
        _ = try await world.source().browse(in: second.path)
        #expect(world.relay.traffic.connections == 1)
    }

    @Test("A read returns the bytes at its offset, a read that crosses the end returns what is left, and a read past the end returns nothing")
    func readsReturnTheBytesAtTheirOffset() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        let content = Self.bytes(300_000)
        try content.write(to: folder.url.appending(path: "Film.mkv"))
        let reader = world.reader("\(folder.path)/Film.mkv")

        #expect(try await reader.fileSize == 300_000)
        #expect(try await reader.read(offset: 0, length: 1000) == content.prefix(1000))
        #expect(try await reader.read(offset: 123_457, length: 70_000) == content[123_457..<193_457])
        #expect(try await reader.read(offset: 299_000, length: 5000) == content.suffix(1000))
        #expect(try await reader.read(offset: 300_000, length: 10) == Data())
        #expect(try await reader.read(offset: 900_000, length: 10) == Data())
        await reader.disconnect()
        #expect(world.relay.traffic.connections == 1)
    }

    @Test("A server that never answers the connect fails at 20 s as a lost connection")
    func silentServerFailsAtTwentySeconds() async throws {
        let world = try await World()
        world.relay.stopReachingServer()
        let listing = Task { try await world.source().browse(in: "") }
        try await world.clock.waitForSleep(dueIn: .seconds(20))
        world.clock.advance(by: .seconds(20))
        do {
            _ = try await listing.value
            Issue.record("a server that never answered listed a folder")
        } catch {
            guard case .source(.connectionLost) = SMBFileSource.mapListError(error, share: "Media", path: "") else {
                Issue.record("a silent server failed as \(error)")
                return
            }
        }
    }

    // Changed: today a socket the network reset comes back from AMSMB2 as EPERM ("smb2_service: POLLHUP"),
    // which the package reads as a refused sign-in, so the listing is not retried and fails as one.
    @Test("The first folder I open after the sockets died lists with no error",
          .disabled("Pending: today a reset socket is read as a refused sign-in. The rewrite fixes it"))
    func folderListsAfterTheSocketsDied() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        try Self.bytes(64).write(to: folder.url.appending(path: "Film.mkv"))
        _ = try await world.source().browse(in: folder.path)
        world.relay.resetConnections()

        let listing = try await world.source().browse(in: folder.path)

        #expect(listing.media.count == 1)
        #expect(world.relay.traffic.connections == 2)
    }

    // Changed: the same EPERM as above, so today the reader reports no transport fault.
    @Test("When a read fails because the connection dropped, the reader reports a transport fault, and the next reader does not get that connection",
          .disabled("Pending: today a reset socket is read as a refused sign-in. The rewrite fixes it"))
    func droppedReadIsATransportFault() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        let content = Self.bytes(200_000)
        try content.write(to: folder.url.appending(path: "Film.mkv"))
        let reader = world.reader("\(folder.path)/Film.mkv")
        #expect(try await reader.fileSize == 200_000)

        world.relay.holdReplies()
        let sent = world.relay.traffic.requests.values.reduce(0, +)
        let read = Task { try await reader.read(offset: 0, length: 100_000) }
        await untilSettled { world.relay.traffic.requests.values.reduce(0, +) > sent }
        world.relay.resetConnections()
        world.relay.releaseReplies()
        await #expect(throws: (any Error).self) { try await read.value }
        #expect(await reader.hadTransportFault)
        await reader.disconnect()

        let next = world.reader("\(folder.path)/Film.mkv")
        #expect(try await next.read(offset: 0, length: 200_000) == content)
        await next.disconnect()
        #expect(world.relay.traffic.connections == 2)
    }

    @Test("After I change a server's password, the next request signs in with the new one")
    func changedPasswordSignsInAgain() async throws {
        let world = try await World()
        _ = try await world.lister(SambaServer.rotating).list(share: "Media", path: "")
        try await world.server.setPassword("second-pass", for: SambaServer.rotating)

        _ = try await world.lister(SambaServer.rotating, password: "second-pass").list(share: "Media", path: "")

        #expect(world.relay.traffic.connections == 2)
    }

    @Test("When the app returns to the foreground, every unused connection is closed, and a connection that was in use across the return is closed when its user is done with it",
          .disabled("Pending: not written yet"))
    func foregroundReturnClosesConnections() async throws {}

    @Test("An unused connection is closed after 60 s, except the last one for a share, and no more than four are kept per share",
          .disabled("Pending: not written yet"))
    func idleConnectionsAreCappedAndAgedOut() async throws {}

    @Test("A host that connects in under 300 ms is lan. One slow connect on a lan host leaves it lan, and two in a row make it wan. Concurrent askers cause one connect, and a failed attempt is not repeated for 60 s",
          .disabled("Pending: not written yet"))
    func linkClassFollowsConnectTime() async throws {}

    // MARK: - Changed by the rewrite

    @Test("When a server stops answering in the middle of a listing or a read, the request fails at 20 s and the connection is closed",
          .disabled("Pending: the rewrite"))
    func stalledRequestClosesTheConnection() async throws {}

    @Test("When I leave a folder while it is still loading, the next folder opens on the same connection",
          .disabled("Pending: the rewrite"))
    func cancelledListingKeepsTheConnection() async throws {}

    @Test("Playing a file opens it once on the server",
          .disabled("Pending: the rewrite"))
    func fileIsOpenedOnce() async throws {}

    @Test("Stopping a file while its last read is still on the wire returns at once, and the connection is used again",
          .disabled("Pending: the rewrite"))
    func stopDuringAReadReturnsAtOnce() async throws {}

    @Test("Reads of one file that are started together are on the wire together, up to eight at once, on one connection",
          .disabled("Pending: the rewrite"))
    func readsOverlapOnOneConnection() async throws {}
}
