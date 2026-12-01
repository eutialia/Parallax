import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

/// Signing in, out, and pairing by Quick Connect, entered where ParallaxFeatures enters:
/// `SessionManager` and the client factory, over the fake server.
@Suite("Signing in to Jellyfin", .timeLimit(.minutes(1)))
struct SignInCases {
    @Test("A password sign-in stores a session named after the server, for the user it signed in")
    func passwordSignIn() async throws {
        let den = FakeJellyfinServer(name: "Den").user("alice", password: "pw")
        let stack = JellyfinStack()

        let session = try await stack.signIn(to: den, as: "alice", password: "pw")

        #expect(session.serverName == "Den")
        #expect(session.user.name == "alice")
        #expect(session.id.rawValue == den.id)
        #expect(await stack.serverStore.active?.id == session.id)
        let relaunched = stack.relaunched()
        try await relaunched.serverStore.load()
        #expect(await relaunched.serverStore.active?.accessToken == session.accessToken)
    }

    @Test("A server that sends no name, an empty one or only spaces is named after its host",
          arguments: [nil, "", "  "] as [String?])
    func unnamedServerTakesItsHost(name: String?) async throws {
        let den = name.map { FakeJellyfinServer(name: $0) } ?? FakeJellyfinServer().sendingNoName()
        den.user("alice", password: "pw")
        let stack = JellyfinStack()

        let session = try await stack.signIn(to: den, as: "alice", password: "pw")

        #expect(session.serverName == den.url.host())
    }

    @Test("A wrong password is refused as bad credentials and stores nothing")
    func wrongPassword() async throws {
        let den = FakeJellyfinServer().user("alice", password: "pw")
        let stack = JellyfinStack()

        await expectAppError(.auth(.invalidCredentials)) {
            try await stack.signIn(to: den, as: "alice", password: "nope")
        }
        #expect(await stack.serverStore.sessions.isEmpty)
    }

    @Test("An unreachable server fails sign-in as a network error and keeps no session")
    func unreachableServer() async throws {
        let den = FakeJellyfinServer().user("alice", password: "pw")
        den.goOffline(failingWith: .cannotFindHost)
        let stack = JellyfinStack()

        await expectAppError(.network(URLError(.cannotFindHost))) {
            try await stack.signIn(to: den, as: "alice", password: "pw")
        }
        #expect(await stack.serverStore.sessions.isEmpty)
    }

    @Test("A server older than Jellyfin 12 is refused before the password is sent",
          arguments: ["11.0.3", "10.10.7"])
    func tooOldServer(version: String) async throws {
        let den = FakeJellyfinServer().user("alice", password: "pw").version(version)
        let stack = JellyfinStack()

        await expectAppError(.serverTooOld(version: version)) {
            try await stack.signIn(to: den, as: "alice", password: "pw")
        }
        #expect(den.requests(to: "/Users/AuthenticateByName").isEmpty)
    }

    @Test("A server is accepted exactly when its version starts with a number of 12 or more", arguments: [
        ("12.0.0", true), ("12", true), ("12-rc1", true), ("13.4.2", true), ("100.0", true),
        ("11.9.9", false), ("9.0", false), ("011.0", false), ("v12.0", false), (".12", false), ("", false), ("unknown", false),
    ])
    func versionGate(version: String, accepted: Bool) async {
        let den = FakeJellyfinServer().user("alice", password: "pw").version(version)
        let signedIn = try? await JellyfinStack().signIn(to: den, as: "alice", password: "pw")
        #expect((signedIn != nil) == accepted)
    }

    @Test("Signing out ends the token on the server and removes the session")
    func signOutEndsTheToken() async throws {
        let den = FakeJellyfinServer().user("alice", password: "pw").library("Films")
        let stack = JellyfinStack()
        let session = try await stack.signIn(to: den, as: "alice", password: "pw")

        try await stack.sessions.signOut(session)

        #expect(await stack.serverStore.sessions.isEmpty)
        await expectAppError(.auth(.tokenInvalidated)) {
            try await JellyfinStack().library(session).collections()
        }
    }

    @Test("Signing out of a server that can't be reached still removes the session")
    func signOutOffline() async throws {
        let den = FakeJellyfinServer().user("alice", password: "pw")
        let stack = JellyfinStack()
        let session = try await stack.signIn(to: den, as: "alice", password: "pw")
        den.goOffline()

        try await stack.sessions.signOut(session)

        #expect(await stack.serverStore.sessions.isEmpty)
    }

    @Test("The server's version reads as it reports it, and an unreachable server throws")
    func serverVersion() async throws {
        let den = FakeJellyfinServer().version("12.4.0")
        let stack = JellyfinStack()
        let client = await stack.clientFactory.make(serverURL: den.url)

        #expect(try await client.serverVersion() == "12.4.0")
        den.goOffline()
        let error = await #expect(throws: URLError.self) { try await client.serverVersion() }
        #expect(error?.code == .cannotConnectToHost)
    }

    @Test("Sign-in, browsing and playback present one device id, the one the install keeps")
    func oneDeviceIdentity() async throws {
        let den = FakeJellyfinServer().user("alice", password: "pw").library("Films").movie("Heat", in: "Films")
        let stack = JellyfinStack()
        let session = try await stack.signIn(to: den, as: "alice", password: "pw")

        _ = try await stack.library(session).collections()
        _ = try await stack.player(session).resolve(item: ItemID(rawValue: den.itemID(of: "Heat")), capabilities: .phone, startTime: nil)

        let deviceIDs = Set(den.requests.compactMap(\.deviceID))
        #expect(deviceIDs == [await stack.deviceID])
        #expect(await stack.relaunched().deviceID == stack.deviceID)
    }
}

@Suite("Quick Connect", .timeLimit(.minutes(1)))
struct QuickConnectCases {
    /// Every status until the stream ends, pausing at a shown code so the server side can act.
    private static func run(
        _ stack: JellyfinStack,
        on server: FakeJellyfinServer,
        atCode: @escaping @Sendable (String) async throws -> Void = { _ in }
    ) async throws -> [QuickConnectStatus] {
        var statuses: [QuickConnectStatus] = []
        for await status in await stack.sessions.signInWithQuickConnect(server: server.url) {
            statuses.append(status)
            if case .polling(let code) = status { try await atCode(code) }
        }
        return statuses
    }

    @Test("An approved code signs in on the next poll and stores the session")
    func approvedCode() async throws {
        let den = FakeJellyfinServer(name: "Den").user("alice")
        let stack = JellyfinStack()

        let statuses = try await Self.run(stack, on: den) { code in
            try await stack.clock.waitForSleep(dueIn: .seconds(5))
            den.approveQuickConnect(code: code, as: "alice")
            stack.clock.advance(by: .seconds(5))
        }

        guard case .signedIn(let session)? = statuses.last else {
            Issue.record("expected a session, got \(statuses)")
            return
        }
        #expect(statuses.first == .waitingForCode)
        #expect(session.user.name == "alice")
        #expect(await stack.serverStore.active?.id == session.id)
    }

    @Test("A code the server let lapse reads as expired, not as a failure")
    func lapsedCode() async throws {
        let den = FakeJellyfinServer().user("alice")
        let stack = JellyfinStack()

        let statuses = try await Self.run(stack, on: den) { _ in
            try await stack.clock.waitForSleep(dueIn: .seconds(5))
            den.expirePendingQuickConnects()
            stack.clock.advance(by: .seconds(5))
        }

        #expect(statuses.last == .expired)
        #expect(await stack.serverStore.sessions.isEmpty)
    }

    @Test("A code nobody approves expires once the polls are spent")
    func unapprovedCode() async throws {
        let den = FakeJellyfinServer().user("alice")
        let stack = JellyfinStack()

        let statuses = try await Self.run(stack, on: den) { _ in
            for _ in 0 ..< 200 {
                try await stack.clock.waitForSleep(dueIn: .seconds(5))
                stack.clock.advance(by: .seconds(5))
            }
        }

        #expect(statuses.last == .expired)
        #expect(den.requests(to: "/QuickConnect/Connect").count == 200)
    }

    @Test("A server that drops off mid-pairing reads as a network failure, not as expired")
    func offlineMidPairing() async throws {
        let den = FakeJellyfinServer().user("alice")
        let stack = JellyfinStack()

        let statuses = try await Self.run(stack, on: den) { _ in
            try await stack.clock.waitForSleep(dueIn: .seconds(5))
            den.goOffline(failingWith: .notConnectedToInternet)
            stack.clock.advance(by: .seconds(5))
        }

        #expect(statuses.last == .failed(reason: AppError.network(URLError(.notConnectedToInternet)).userMessage))
    }

    @Test("An unreachable or too-old server fails before a code is asked for")
    func failsBeforeACode() async throws {
        let old = FakeJellyfinServer().user("alice").version("11.0.3")
        let gone = FakeJellyfinServer().user("alice")
        gone.goOffline(failingWith: .cannotFindHost)
        let stack = JellyfinStack()

        #expect(try await Self.run(stack, on: old) == [.failed(reason: "Parallax needs Jellyfin 12 or newer. This server runs 11.0.3.")])
        #expect(try await Self.run(stack, on: gone) == [.failed(reason: AppError.network(URLError(.cannotFindHost)).userMessage)])
        #expect(old.requests(to: "/QuickConnect/Initiate").isEmpty)
    }

    @Test("A failed exchange after approval reports a failure and stores no session")
    func failedExchange() async throws {
        let den = FakeJellyfinServer().user("alice")
        den.fail(.quickConnectSignIn, status: 500)
        let stack = JellyfinStack()

        let statuses = try await Self.run(stack, on: den) { code in
            try await stack.clock.waitForSleep(dueIn: .seconds(5))
            den.approveQuickConnect(code: code, as: "alice")
            stack.clock.advance(by: .seconds(5))
        }

        #expect(statuses.last == .failed(reason: AppError.server(statusCode: 500, message: nil).userMessage))
        #expect(await stack.serverStore.sessions.isEmpty)
    }

    @Test("A pairing torn down after approval never exchanges the secret")
    func cancelledPairing() async throws {
        let den = FakeJellyfinServer().user("alice")
        let stack = JellyfinStack()
        let stream = await stack.sessions.signInWithQuickConnect(server: den.url)
        let (codes, shown) = AsyncStream.makeStream(of: String.self)

        let pairing = Task {
            for await status in stream {
                if case .polling(let code) = status { shown.yield(code) }
            }
        }
        var iterator = codes.makeAsyncIterator()
        let code = try #require(await iterator.next())
        try await stack.clock.waitForSleep(dueIn: .seconds(5))
        den.approveQuickConnect(code: code, as: "alice")
        pairing.cancel()
        await pairing.value
        await untilSettled { stack.clock.pendingSleeps.isEmpty }
        stack.clock.advance(by: .seconds(5))

        #expect(den.requests(to: "/Users/AuthenticateWithQuickConnect").isEmpty)
        #expect(await stack.serverStore.sessions.isEmpty)
    }
}
