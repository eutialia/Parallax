import Foundation
import os
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import Testing

/// What a signed-in SMB share does, entered where ParallaxFeatures enters and run against a real
/// Samba server. Only the network between the two (`SMBRelay`) and the clock are the case's.
@Suite("An SMB share", .tags(.needsContainer), .timeLimit(.minutes(1)))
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

        func shares(_ account: SambaServer.Account = SambaServer.viewer, password: String? = nil) async throws -> [OfferedShare] {
            try await connections.shares(credentials(account, password: password))
        }

        func share(_ name: String = "Media", _ account: SambaServer.Account = SambaServer.viewer,
                   password: String? = nil) -> any FileShare {
            connections.share(credentials(account, password: password), name)
        }

        func source(share name: String = "Media") -> FileSource {
            FileSource(share: share(name))
        }

        func reader(_ path: String, share name: String = "Media") -> any RemoteFile {
            share(name).open(path)
        }
    }

    private static func bytes(_ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    }

    @Test("When I connect with a correct account, I see the server's shares, without the hidden ones whose names end in $")
    func sharesAreListedWithoutHiddenOnes() async throws {
        let world = try await World()
        let shares = try await world.shares().map(\.name).sorted()
        #expect(shares == ["Backup", "Locked", "Media"])
    }

    @Test("A wrong password fails as a sign-in error, and a folder or a share that is gone fails as not found")
    func signInAndMissingFolderAreToldApart() async throws {
        let world = try await World()
        do {
            _ = try await world.shares(password: "not-the-password")
            Issue.record("a wrong password listed shares")
        } catch {
            guard case .auth(.invalidCredentials) = FileSource.mapShareListError(error, host: world.relay.host) else {
                Issue.record("a wrong password failed as \(error)")
                return
            }
        }
        do {
            _ = try await world.source().browse(in: "no-such-folder-\(UUID().uuidString)")
            Issue.record("a folder that is gone was browsed")
        } catch {
            guard case .source(.notFound) = FileSource.mapListError(error, share: "Media", path: "gone") else {
                Issue.record("a folder that is gone failed as \(error)")
                return
            }
        }
        do {
            _ = try await world.source(share: "Gone").browse(in: "")
            Issue.record("a share that is gone was browsed")
        } catch {
            guard case .source(.notFound) = FileSource.mapListError(error, share: "Gone", path: "") else {
                Issue.record("a share that is gone failed as \(error)")
                return
            }
        }
    }

    @Test("A share my account cannot open fails as permission denied")
    func lockedShareIsPermissionDenied() async throws {
        let world = try await World()
        do {
            _ = try await world.source(share: "Locked").browse(in: "")
            Issue.record("a share the account cannot open was browsed")
        } catch {
            guard case .source(.permissionDenied) = FileSource.mapListError(error, share: "Locked", path: "") else {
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

        let listing = try await world.source().browse(in: folder.path, sort: BrowseSort(field: .name, direction: .ascending))

        #expect(listing.folders.map(\.name) == ["Season 1"])
        #expect(listing.folders.allSatisfy { $0.isDirectory })
        #expect(listing.media.count == 1)
        #expect(listing.media.first?.id == FileSource.itemID(share: "Media", path: "\(folder.path)/Film.mkv"))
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

    @Test("The second folder I open on a share signs in no second time")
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
        await reader.close()

        // Larger than one read request carries.
        let poster = Self.bytes(3_500_000)
        try poster.write(to: folder.url.appending(path: "Film-poster.jpg"))
        let large = world.reader("\(folder.path)/Film-poster.jpg")
        #expect(try await large.read(offset: 100, length: 4_000_000) == poster.dropFirst(100))
        await large.close()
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
            guard case .source(.connectionLost) = FileSource.mapListError(error, share: "Media", path: "") else {
                Issue.record("a silent server failed as \(error)")
                return
            }
        }
    }

    @Test("The first folder I open after the sockets died lists with no error")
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

    @Test("When a read fails because the connection dropped, the reader reports a transport fault, and the next reader does not get that connection")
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
        await reader.close()

        let next = world.reader("\(folder.path)/Film.mkv")
        #expect(try await next.read(offset: 0, length: 200_000) == content)
        await next.close()
        #expect(world.relay.traffic.connections == 2)
    }

    @Test("A film opens on a new connection when the server closed the unused one from the folder before it")
    func closedUnusedConnectionIsNotHandedOut() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        let content = Self.bytes(5000)
        try content.write(to: folder.url.appending(path: "Film.mkv"))
        _ = try await world.source().browse(in: folder.path)

        world.relay.resetConnections()
        // The connection's own thread hears the close a moment later.
        try await Task.sleep(for: .seconds(0.3))
        let film = world.reader("\(folder.path)/Film.mkv")

        #expect(try await film.read(offset: 0, length: 5000) == content)
        await film.close()
        #expect(world.relay.traffic.connections == 2)
    }

    @Test("After I change a server's password, the next request signs in with the new one")
    func changedPasswordSignsInAgain() async throws {
        let world = try await World()
        _ = try await world.share("Media", SambaServer.rotating).list("")
        try await world.server.setPassword("second-pass", for: SambaServer.rotating)

        _ = try await world.share("Media", SambaServer.rotating, password: "second-pass").list("")

        #expect(world.relay.traffic.connections == 2)
    }

    @Test("When the app returns to the foreground, every unused connection is closed, and a connection that was in use across the return is closed when its user is done with it")
    func foregroundReturnClosesConnections() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        let content = Self.bytes(50_000)
        try content.write(to: folder.url.appending(path: "Film.mkv"))
        let playing = world.reader("\(folder.path)/Film.mkv")
        #expect(try await playing.read(offset: 0, length: 1000) == content.prefix(1000))
        _ = try await world.source().browse(in: folder.path)
        #expect(world.relay.traffic.connections == 2)

        await world.connections.flushIdle()

        await untilSettled { world.relay.traffic.closedByClient == 1 }
        #expect(world.relay.traffic.closedByClient == 1)
        #expect(try await playing.read(offset: 1000, length: 1000) == content[1000..<2000])
        await playing.close()
        await untilSettled { world.relay.traffic.closedByClient == 2 }
        #expect(world.relay.traffic.closedByClient == 2)
        _ = try await world.source().browse(in: folder.path)
        #expect(world.relay.traffic.connections == 3)
    }

    @Test("An unused connection is closed after 60 s, except the last one for a share, and no more than four are kept per share")
    func idleConnectionsAreCappedAndAgedOut() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        try Self.bytes(5000).write(to: folder.url.appending(path: "Film.mkv"))
        let readers = (0..<5).map { _ in world.reader("\(folder.path)/Film.mkv") }
        for reader in readers { _ = try await reader.read(offset: 0, length: 100) }
        #expect(world.relay.traffic.connections == 5)

        for reader in readers { await reader.close() }
        await untilSettled { world.relay.traffic.closedByClient == 1 }
        #expect(world.relay.traffic.closedByClient == 1)

        try await world.clock.waitForSleep(dueIn: .seconds(30))
        world.clock.advance(by: .seconds(60))
        await untilSettled { world.relay.traffic.closedByClient == 4 }
        #expect(world.relay.traffic.closedByClient == 4)
        _ = try await world.source().browse(in: folder.path)
        #expect(world.relay.traffic.connections == 5)
    }

    @Test("A host that connects in under 300 ms is lan. One slow connect on a lan host leaves it lan, and two in a row make it wan. Concurrent askers cause one connect, and a failed attempt is not repeated for 60 s")
    func linkClassFollowsConnectTime() async throws {
        let world = try await World()
        let refused = world.share(password: "not-the-password")
        let share = world.share()

        #expect(await refused.measureLinkClass() == nil)
        #expect(await share.measureLinkClass() == nil)
        #expect(world.relay.traffic.connections == 1)
        world.clock.advance(by: .seconds(60))

        world.relay.holdReplies()
        let first = Task { await share.measureLinkClass() }
        let second = Task { await share.measureLinkClass() }
        await untilSettled { world.relay.traffic.count(.negotiate) == 2 }
        world.relay.releaseReplies()
        #expect(await first.value == .lan)
        #expect(await second.value == .lan)
        #expect(world.relay.traffic.connections == 2)

        try await slowConnect(in: world)
        #expect(await share.linkClass == .lan)
        try await slowConnect(in: world)
        #expect(await share.linkClass == .wan)
    }

    /// One sign-in whose replies arrive 400 ms after it started.
    private func slowConnect(in world: World) async throws {
        await world.connections.flushIdle()
        let before = world.relay.traffic.count(.negotiate)
        world.relay.holdReplies()
        let listing = Task { try await world.source().browse(in: "") }
        await untilSettled { world.relay.traffic.count(.negotiate) > before }
        world.clock.advance(by: .milliseconds(400))
        world.relay.releaseReplies()
        _ = try await listing.value
    }

    @Test("When a server stops answering in the middle of a listing or a read, the request fails at 20 s and the connection is closed")
    func stalledRequestClosesTheConnection() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        try Self.bytes(5000).write(to: folder.url.appending(path: "Film.mkv"))

        // On a connection that already listed once: a stall is not answered with a second sign-in.
        _ = try await world.source().browse(in: folder.path)
        let listed = world.relay.traffic.count(.queryDirectory)
        world.relay.holdReplies(from: .queryDirectory)
        let listing = Task { try await world.source().browse(in: folder.path) }
        await untilSettled { world.relay.traffic.count(.queryDirectory) > listed }
        try await world.clock.waitForSleep(dueIn: .seconds(20))
        world.clock.advance(by: .seconds(20))
        do {
            _ = try await listing.value
            Issue.record("a listing the server never answered returned")
        } catch {
            guard case .source(.connectionLost) = FileSource.mapListError(error, share: "Media", path: folder.path) else {
                Issue.record("a stalled listing failed as \(error)")
                return
            }
        }
        await untilSettled { world.relay.traffic.closedByClient == 1 }
        #expect(world.relay.traffic.connections == 1)
        world.relay.releaseReplies()

        let reader = world.reader("\(folder.path)/Film.mkv")
        #expect(try await reader.fileSize == 5000)
        world.relay.holdReplies(from: .read)
        let read = Task { try await reader.read(offset: 0, length: 1000) }
        await untilSettled { world.relay.traffic.count(.read) == 1 }
        try await world.clock.waitForSleep(dueIn: .seconds(20))
        world.clock.advance(by: .seconds(20))
        await #expect(throws: FileShareError.timedOut) { try await read.value }
        #expect(await reader.hadTransportFault)
        await untilSettled { world.relay.traffic.closedByClient == 2 }
        #expect(world.relay.traffic.closedByClient == 2)
    }

    @Test("When I leave a folder while it is still loading, the next folder opens on the same connection")
    func cancelledListingKeepsTheConnection() async throws {
        let world = try await World()
        let first = try world.server.makeMediaFolder()
        _ = try await world.source().browse(in: first.path)
        let listed = world.relay.traffic.count(.queryDirectory)

        world.relay.holdReplies(from: .queryDirectory)
        let loading = Task { try await world.source().browse(in: first.path) }
        await untilSettled { world.relay.traffic.count(.queryDirectory) > listed }
        loading.cancel()
        await #expect(throws: CancellationError.self) { try await loading.value }
        world.relay.releaseReplies()

        _ = try await world.source().browse(in: first.path)
        #expect(world.relay.traffic.connections == 1)
    }

    @Test("Playing a file opens it once on the server")
    func fileIsOpenedOnce() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        let content = Self.bytes(400_000)
        try content.write(to: folder.url.appending(path: "Film.mkv"))
        let reader = world.reader("\(folder.path)/Film.mkv")

        // The first reads arrive together, before the file is open.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    let offset = index * 20_000
                    let read = try await reader.read(offset: UInt64(offset), length: 20_000)
                    #expect(read == content[offset..<(offset + 20_000)])
                }
            }
            try await group.waitForAll()
        }
        #expect(try await reader.fileSize == 400_000)
        await reader.close()

        await untilSettled { world.relay.traffic.count(.close) == 1 }
        #expect(world.relay.traffic.count(.create) == 1)
        #expect(world.relay.traffic.count(.close) == 1)
    }

    @Test("Stopping a file while its reads are still on the wire returns at once, and the connection is used again")
    func stopDuringAReadReturnsAtOnce() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        let content = Self.bytes(50_000)
        try content.write(to: folder.url.appending(path: "Film.mkv"))
        let reader = world.reader("\(folder.path)/Film.mkv")
        #expect(try await reader.fileSize == 50_000)

        // Ten reads: eight on the wire and two still waiting their turn.
        world.relay.holdReplies(from: .read)
        let cancelled = OSAllocatedUnfairLock(initialState: 0)
        for index in 0..<10 {
            Task {
                do {
                    _ = try await reader.read(offset: UInt64(index * 1000), length: 1000)
                } catch is CancellationError {
                    cancelled.withLock { $0 += 1 }
                }
            }
        }
        await untilSettled { world.relay.traffic.count(.read) == 8 }
        await reader.close()
        await untilSettled { cancelled.withLock { $0 } == 10 }
        #expect(cancelled.withLock { $0 } == 10)

        // The stopped file is closed on the server only once its read's reply is in: the SMB
        // library writes to the file's handle when that reply arrives. The next file's open goes
        // out on the same socket, so a close sent early would have reached the server before it.
        let next = world.reader("\(folder.path)/Film.mkv")
        let nextRead = Task { try await next.read(offset: 0, length: 50_000) }
        await untilSettled { world.relay.traffic.count(.create) == 2 }
        #expect(world.relay.traffic.count(.close) == 0)
        #expect(world.relay.traffic.count(.read) == 8)
        world.relay.releaseReplies()

        #expect(try await nextRead.value == content)
        await next.close()
        #expect(world.relay.traffic.connections == 1)
        await untilSettled { world.relay.traffic.count(.close) == 2 }
        #expect(world.relay.traffic.count(.close) == 2)
    }

    @Test("Stopping a file while it is still being opened closes it on the server, and the connection is used again")
    func stopDuringTheOpenClosesTheFile() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        let content = Self.bytes(50_000)
        try content.write(to: folder.url.appending(path: "Film.mkv"))
        _ = try await world.source().browse(in: folder.path)
        let reader = world.reader("\(folder.path)/Film.mkv")

        // Listing the folder opened and closed it, so the file's own requests are counted from here.
        let (opened, closed) = (world.relay.traffic.count(.create), world.relay.traffic.count(.close))
        world.relay.holdReplies(from: .create)
        let read = Task { try await reader.read(offset: 0, length: 1000) }
        await untilSettled { world.relay.traffic.count(.create) == opened + 1 }
        await reader.close()
        world.relay.releaseReplies()
        await #expect(throws: CancellationError.self) { try await read.value }

        await untilSettled { world.relay.traffic.count(.close) == closed + 1 }
        #expect(world.relay.traffic.count(.close) == closed + 1)
        let next = world.reader("\(folder.path)/Film.mkv")
        #expect(try await next.read(offset: 0, length: 50_000) == content)
        await next.close()
        #expect(world.relay.traffic.connections == 1)
    }

    @Test("A file whose owner gives its connection up closes it, and the next file signs in again")
    func givenUpConnectionIsClosed() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        let content = Self.bytes(50_000)
        try content.write(to: folder.url.appending(path: "Film.mkv"))
        let reader = world.reader("\(folder.path)/Film.mkv")
        #expect(try await reader.read(offset: 0, length: 50_000) == content)

        await reader.markUnreusable()
        await reader.close()

        await untilSettled { world.relay.traffic.closedByClient == 1 }
        let next = world.reader("\(folder.path)/Film.mkv")
        #expect(try await next.read(offset: 0, length: 50_000) == content)
        await next.close()
        #expect(world.relay.traffic.connections == 2)
    }

    @Test("Reads of one file that are started together are on the wire together, up to eight at once, on one connection")
    func readsOverlapOnOneConnection() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        let content = Self.bytes(100_000)
        try content.write(to: folder.url.appending(path: "Film.mkv"))
        let reader = world.reader("\(folder.path)/Film.mkv")
        #expect(try await reader.fileSize == 100_000)

        world.relay.holdReplies(from: .read)
        let reads = (0..<10).map { index in
            Task { try await reader.read(offset: UInt64(index * 10_000), length: 10_000) }
        }
        await untilSettled { world.relay.traffic.count(.read) == 8 }
        // Eight are out and none is answered. One answer lets exactly one more go.
        world.relay.releaseOneReply()
        await untilSettled { world.relay.traffic.count(.read) == 9 }
        world.relay.releaseOneReply()
        await untilSettled { world.relay.traffic.count(.read) == 10 }
        world.relay.releaseReplies()

        for (index, read) in reads.enumerated() {
            #expect(try await read.value == content[(index * 10_000)..<((index + 1) * 10_000)])
        }
        await reader.close()
        #expect(world.relay.traffic.connections == 1)
    }

    @Test("A read longer than one request carries is on the wire as several requests at once, and none is sent past the end of a file whose size is known")
    func longReadGoesOutAsOverlappingRequests() async throws {
        let world = try await World()
        let folder = try world.server.makeMediaFolder()
        let content = Self.bytes(2_600_000)
        try content.write(to: folder.url.appending(path: "Film.mkv"))
        let reader = world.reader("\(folder.path)/Film.mkv")
        #expect(try await reader.fileSize == 2_600_000)

        world.relay.holdReplies(from: .read)
        let whole = Task { try await reader.read(offset: 0, length: 3 << 20) }
        // 1 MiB each: two whole ones and the one that crosses the end, none answered yet.
        await untilSettled { world.relay.traffic.count(.read) == 3 }
        world.relay.releaseReplies()

        #expect(try await whole.value == content)
        #expect(world.relay.traffic.count(.read) == 3, "a request was sent past the file's end")
        await reader.close()
        #expect(world.relay.traffic.connections == 1)
    }
}
