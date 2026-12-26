import Foundation
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import Testing

/// The cases every share passes: the in-memory one ParallaxFeatures scenarios use, SMB against
/// Samba, and WebDAV against its HTTP edge. They keep the in-memory share honest. The SMB ones
/// also meet the 20-second deadline every request has, on the clock the connections count it on.
@Suite("Every share", .tags(.needsContainer), .timeLimit(.minutes(1)))
struct FileShareContractCases {
    enum Kind: String, CaseIterable, Sendable {
        case inMemory, samba, webDAV
    }

    enum SMBKind: String, CaseIterable, Sendable {
        case inMemory, samba
    }

    /// An SMB server that answers until a case makes it stop, on the clock its connections count
    /// their deadlines on.
    private struct SilentShelf {
        let shelf: Shelf
        let clock: TestClock
        /// Sign-ins the server has seen.
        let signIns: @Sendable () -> Int
        /// From now on no sign-in is answered.
        let stopAnsweringSignIns: @Sendable () async -> Void
        /// From now on no read is answered, until `answerAgain`.
        let stopAnsweringReads: @Sendable () async -> Void
        let answerAgain: @Sendable () async -> Void
    }

    /// A share whose folder `Shelf` holds a folder `Season 1` and a 3000-byte `Film.mkv`.
    private struct Shelf {
        let share: any FileShare
        let wrongPassword: any FileShare
        let folder: String
        /// What has to outlive the case: a relay, a server.
        let kept: [any Sendable]

        var film: String { "\(folder)/Film.mkv" }
    }

    private static let film = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 &* 7) })

    private static func shelf(_ kind: Kind) async throws -> Shelf {
        switch kind {
        case .inMemory: return try await silentShelf(.inMemory).shelf
        case .samba: return try await silentShelf(.samba).shelf
        case .webDAV:
            let server = FakeWebDAVServer()
            server.addFolder("Media/Shelf/Season 1")
            server.addFile("Media/Shelf/Film.mkv", contents: film)
            let connections = WebDAVConnections(configuration: FakeWebDAVServer.configuration)
            return Shelf(share: connections.share(server.account(), folder: "Media"),
                         wrongPassword: connections.share(server.account(password: "wrong"), folder: "Media"),
                         folder: "Shelf", kept: [server])
        }
    }

    private static func silentShelf(_ kind: SMBKind) async throws -> SilentShelf {
        let clock = TestClock()
        switch kind {
        case .inMemory:
            let server = InMemorySMBServer(clock: clock)
            server.acceptOnly(password: "right")
            server.setFolder([
                FileEntry(name: "Season 1", isDirectory: true, size: 0, modifiedAt: .now),
                FileEntry(name: "Film.mkv", isDirectory: false, size: 3000, modifiedAt: .now),
            ], share: "Media", path: "Shelf")
            server.setContents(film, atPath: "Shelf/Film.mkv")
            let connections = server.connections()
            func share(_ password: String) -> any FileShare {
                connections.share(SMBCredentials(host: "nas.test", username: "viewer", password: password, domain: ""), "Media")
            }
            return SilentShelf(
                shelf: Shelf(share: share("right"), wrongPassword: share("wrong"), folder: "Shelf", kept: [server]),
                clock: clock,
                signIns: { server.signIns },
                stopAnsweringSignIns: { await server.connectGate.close() },
                stopAnsweringReads: { await server.fileGate.close() },
                answerAgain: {
                    await server.connectGate.open()
                    await server.fileGate.open()
                })
        case .samba:
            let server = try await SambaServer.shared
            let relay = try await SMBRelay.start(upstreamPort: server.port)
            let folder = try server.makeMediaFolder()
            try FileManager.default.createDirectory(at: folder.url.appending(path: "Season 1"), withIntermediateDirectories: true)
            try film.write(to: folder.url.appending(path: "Film.mkv"))
            let connections = SMBConnections.live(clock: clock)
            func share(_ password: String) -> any FileShare {
                connections.share(SMBCredentials(host: relay.host, username: SambaServer.viewer.username,
                                                 password: password, domain: "WORKGROUP"), "Media")
            }
            return SilentShelf(
                shelf: Shelf(share: share(SambaServer.viewer.password), wrongPassword: share("wrong"),
                             folder: folder.path, kept: [relay]),
                clock: clock,
                signIns: { relay.traffic.connections },
                stopAnsweringSignIns: { relay.stopReachingServer() },
                stopAnsweringReads: { relay.holdReplies(from: .read) },
                answerAgain: { relay.releaseReplies() })
        }
    }

    @Test("When I connect with a correct account, I see the server's shares, without the hidden ones whose names end in $",
          arguments: SMBKind.allCases)
    func sharesAreListedWithoutHiddenOnes(_ kind: SMBKind) async throws {
        let listed: [OfferedShare]
        switch kind {
        case .inMemory:
            let server = InMemorySMBServer(clock: TestClock())
            server.setShareListOutcome(.shares(["Backup", "Locked", "Media", "Vault$"].map { OfferedShare(name: $0, comment: "") }))
            listed = try await server.connections().shares(
                SMBCredentials(host: "nas.test", username: "viewer", password: "right", domain: ""))
        case .samba:
            let server = try await SambaServer.shared
            let relay = try await SMBRelay.start(upstreamPort: server.port)
            listed = try await SMBConnections.live(clock: TestClock()).shares(
                SMBCredentials(host: relay.host, username: SambaServer.viewer.username,
                               password: SambaServer.viewer.password, domain: "WORKGROUP"))
            withExtendedLifetime(relay) {}
        }

        #expect(listed.map(\.name).sorted() == ["Backup", "Locked", "Media"])
    }

    @Test("A listing returns the folder's entries with their names, kinds and sizes", arguments: Kind.allCases)
    func listingReturnsEntries(_ kind: Kind) async throws {
        let shelf = try await Self.shelf(kind)

        let entries = try await shelf.share.list(shelf.folder).sorted { $0.name < $1.name }

        #expect(entries.map(\.name) == ["Film.mkv", "Season 1"])
        #expect(entries.map(\.isDirectory) == [false, true])
        #expect(entries.first?.size == 3000)
    }

    @Test("A read past the end of a file returns nothing, and one across the end returns what is left",
          arguments: Kind.allCases)
    func readsAtTheEnd(_ kind: Kind) async throws {
        let shelf = try await Self.shelf(kind)
        let file = shelf.share.open(shelf.film)

        let size = try await file.fileSize
        let across = try await file.read(offset: 2990, length: 100)
        let atEnd = try await file.read(offset: 3000, length: 10)
        let past = try await file.read(offset: 5000, length: 10)
        await file.close()

        #expect(size == 3000)
        #expect(across == Self.film.subdata(in: 2990..<3000))
        #expect(atEnd.isEmpty)
        #expect(past.isEmpty)
    }

    @Test("A wrong password fails as a sign-in error, and a folder or file that is gone fails as not found",
          arguments: Kind.allCases)
    func failuresAreToldApart(_ kind: Kind) async throws {
        let shelf = try await Self.shelf(kind)

        await #expect(throws: FileShareError.signInRefused) { try await shelf.wrongPassword.list(shelf.folder) }
        await #expect(throws: FileShareError.notFound) { try await shelf.share.list("\(shelf.folder)/Gone") }
        let gone = shelf.share.open("\(shelf.folder)/Gone.mkv")
        await #expect(throws: FileShareError.notFound) { try await gone.fileSize }
        await gone.close()
    }

    @Test("A host that never answers the sign-in fails it at 20 s as timed out", arguments: SMBKind.allCases)
    func unansweredSignInTimesOut(_ kind: SMBKind) async throws {
        let silent = try await Self.silentShelf(kind)
        await silent.stopAnsweringSignIns()

        async let listing = silent.shelf.share.list(silent.shelf.folder)
        try await silent.clock.waitForSleep(dueIn: .seconds(20))
        silent.clock.advance(by: .seconds(20))

        do {
            _ = try await listing
            Issue.record("a host that never answered listed a folder")
        } catch {
            #expect(error as? FileShareError == .timedOut)
        }
        await silent.answerAgain()
    }

    @Test("A read the server never answers fails at 20 s as timed out and closes its connection, so the next file signs in again",
          arguments: SMBKind.allCases)
    func unansweredReadTimesOut(_ kind: SMBKind) async throws {
        let silent = try await Self.silentShelf(kind)
        let file = silent.shelf.share.open(silent.shelf.film)
        #expect(try await file.fileSize == 3000)
        let signedIn = silent.signIns()
        await silent.stopAnsweringReads()

        async let read = file.read(offset: 0, length: 100)
        try await silent.clock.waitForSleep(dueIn: .seconds(20))
        silent.clock.advance(by: .seconds(20))
        do {
            _ = try await read
            Issue.record("a read the server never answered returned")
        } catch {
            #expect(error as? FileShareError == .timedOut)
        }
        await file.close()
        await silent.answerAgain()
        let next = silent.shelf.share.open(silent.shelf.film)
        let bytes = try await next.read(offset: 0, length: 100)
        await next.close()

        #expect(bytes == Self.film.prefix(100))
        #expect(silent.signIns() == signedIn + 1)
    }
}
