import Foundation
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Sign in", .timeLimit(.minutes(1)))
struct SignInScenarios {
    @Test("signing in from login moves to home and replays the launch reveal over its first boot")
    func signingInMovesLoginToHome() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let world = try await AppWorld.launch()
        try await world.until { world.app.launchGate.isFinished }

        try await world.app.signIn(server: den.url, username: "ana", password: "hunter2")

        #expect(world.app.router.destination == .home)
        try await world.until { !world.app.launchGate.isFinished }
        #expect(await world.serverRows() == [AppWorld.ServerRow(name: "Den", signedIn: true)])
    }

    /// Each way of not reaching a server says what to check: the connection, the server's
    /// responsiveness, or the address. Any other transport failure reads as a plain retry.
    @Test("signing in to a server that can't be reached says what to check, and stays on login", arguments: [
        (URLError.Code.notConnectedToInternet, "Couldn’t reach your server. Check your connection."),
        (.networkConnectionLost, "Couldn’t reach your server. Check your connection."),
        (.timedOut, "Your server took too long to respond. Try again."),
        (.cannotFindHost, "Couldn’t find your server. Check the URL, or make sure it’s online."),
        (.cannotConnectToHost, "Couldn’t find your server. Check the URL, or make sure it’s online."),
        (.secureConnectionFailed, "The connection failed. Try again."),
    ])
    func unreachableServerSaysWhatToCheck(failure: URLError.Code, message: String) async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        den.goOffline(failingWith: failure)
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.username = "ana"
        login.password = "hunter2"

        await login.submit()

        #expect(login.errorMessage == message)
        #expect(world.app.router.destination == .login)
        #expect(await world.serverRows() == [])
    }

    @Test("signing in with a wrong password shows the server's error, stays on login and saves nothing")
    func wrongPasswordStaysOnLogin() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.username = "ana"
        login.password = "hunter3"

        await login.submit()

        #expect(login.errorMessage == "Incorrect username or password.")
        #expect(world.app.router.destination == .login)
        #expect(await world.serverRows() == [])
    }

    @Test("a server address typed without a scheme is normalized, and sign-in succeeds against it")
    func addressWithoutSchemeSignsIn() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = " \(try #require(den.url.host())) "
        login.username = "ana"
        login.password = "hunter2"

        await login.submit()

        #expect(login.errorMessage == nil)
        #expect(world.app.router.destination == .home)
        #expect(await world.serverRows() == [AppWorld.ServerRow(name: "Den", signedIn: true)])
    }

    @Test("Quick Connect shows a code, and once the server approves it the app lands on home with the server saved")
    func quickConnectApproval() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.switchToQuickConnect()
        let quickConnect = login.makeQuickConnectModel()

        #expect(quickConnect.statusText == "Getting a code from your server…")

        let pairing = Task { await quickConnect.consume(serverURLInput: login.serverURLInput) }
        try await world.until { quickConnect.uiState == .showingCode("100001") }
        #expect(quickConnect.statusText == "Open Jellyfin on the web, go to your user menu → Quick Connect, and enter this code:")
        #expect(world.app.router.destination == .login)

        try await world.clock.waitForSleep(dueIn: .seconds(5))
        den.approveQuickConnect(code: "100001", as: "ana")
        world.clock.advance(by: .seconds(5))
        await pairing.value

        #expect(quickConnect.uiState == .signingIn)
        #expect(quickConnect.statusText == "Signing you in…")
        #expect(world.app.router.destination == .home)
        #expect(await world.serverRows() == [AppWorld.ServerRow(name: "Den", signedIn: true)])
    }

    // Changed: Connect was off while the server checked, so a server that never answered could not
    // be given up on.
    @Test("Connect turns into Cancel while the server checks the password, and back if it refuses")
    func connectWorksWhileTheServerChecks() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.username = "ana"
        login.password = "hunter3"
        #expect(!login.isWorking)
        #expect(login.primaryTitle == "Connect" && login.isPrimaryEnabled)
        den.holdResponses()

        let signIn = Task { await login.primaryAction() }
        try await world.until { login.isWorking }
        #expect(!login.canConnect)
        #expect(login.primaryTitle == "Cancel" && login.isPrimaryEnabled)
        den.releaseResponses()
        await signIn.value

        #expect(!login.isWorking)
        #expect(login.primaryTitle == "Connect" && login.isPrimaryEnabled)
        #expect(login.errorMessage == "Incorrect username or password.")
    }

    @Test("Cancelling a sign-in the server is slow to answer saves nothing and stays on login without an error, and the next try signs in")
    func cancelledSignInSavesNothing() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.username = "ana"
        login.password = "hunter2"
        den.holdResponses()
        let signIn = Task { await login.primaryAction() }
        try await world.until { login.isWorking && den.heldResponseCount == 1 }
        // The server knows the app; its answer to the password is the one that comes too late.
        den.answerHeldResponses()
        try await world.until { den.heldResponseCount == 1 }

        await login.primaryAction()
        den.releaseResponses()
        await signIn.value

        #expect(!login.isWorking)
        #expect(login.errorMessage == nil)
        #expect(world.app.router.destination == .login)
        #expect(await world.serverRows() == [])

        await login.primaryAction()
        #expect(world.app.router.destination == .home)
        #expect(await world.serverRows() == [AppWorld.ServerRow(name: "Den", signedIn: true)])
    }

    @Test("Connect pressed again right after Cancel is a sign-in of its own: the button offers Cancel until it is done")
    func retryRightAfterCancel() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.username = "ana"
        login.password = "hunter2"
        den.holdResponses()
        let first = Task { await login.primaryAction() }
        try await world.until { login.isWorking }

        await login.primaryAction()
        let second = Task { await login.primaryAction() }
        try await world.until { login.isWorking }
        await first.value

        #expect(login.primaryTitle == "Cancel")
        den.releaseResponses()
        await second.value
        #expect(world.app.router.destination == .home)
    }

    @Test("Leaving the sign-in form while the server is slow to answer stops that sign-in")
    func leavingTheFormStopsTheSignIn() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.username = "ana"
        login.password = "hunter2"
        den.holdResponses()
        let signIn = Task { await login.primaryAction() }
        try await world.until { login.isWorking && den.heldResponseCount == 1 }

        login.cancel()
        den.releaseResponses()
        await signIn.value

        #expect(world.app.router.destination == .login)
        #expect(await world.serverRows() == [])
    }

    @Test("Going to Quick Connect while the server is slow to answer the password stops that sign-in")
    func quickConnectStopsThePasswordSignIn() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.username = "ana"
        login.password = "hunter2"
        den.holdResponses()
        let signIn = Task { await login.primaryAction() }
        try await world.until { login.isWorking && den.heldResponseCount == 1 }

        login.switchToQuickConnect()
        den.releaseResponses()
        await signIn.value

        #expect(login.mode == .quickConnect)
        #expect(world.app.router.destination == .login)
        #expect(await world.serverRows() == [])
    }

    @Test("a server that left the network since my last visit to the sign-in form is no longer listed there")
    func nextVisitListsWhatIsThereNow() async throws {
        let den = FakeJellyfinServer(name: "Den")
        let attic = FakeJellyfinServer(name: "Attic")
        let world = try await AppWorld.launch(discovering: [den])
        let first = LoginViewModel(app: world.app)
        let visit = Task { await first.discoverServers() }
        try await world.until { first.discoveredServers.map(\.name) == ["Den"] }
        visit.cancel()
        await visit.value

        try world.lanServersAreNow([attic])
        let second = LoginViewModel(app: world.app)
        world.mount { await second.discoverServers() }
        try await world.until { second.serverURLInput == attic.url.absoluteString }

        #expect(second.discoveredServers.map(\.name) == ["Attic"])
    }

    @Test("Quick Connect on a server that has it turned off says so, not that the password is wrong")
    func quickConnectTurnedOff() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        den.turnOffQuickConnect()
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.switchToQuickConnect()
        let quickConnect = login.makeQuickConnectModel()

        await quickConnect.consume(serverURLInput: login.serverURLInput)

        #expect(quickConnect.statusText == "Quick Connect is turned off on this server. Sign in with your username and password instead.")
        #expect(await world.serverRows() == [])
    }

    @Test("a server found on the LAN pre-fills the login address")
    func discoveredServerPrefillsAddress() async throws {
        let den = FakeJellyfinServer(name: "Den")
        let world = try await AppWorld.launch(discovering: [den])
        let login = LoginViewModel(app: world.app)

        let discovery = Task { await login.discoverServers() }
        try await world.until { login.serverURLInput == den.url.absoluteString }
        discovery.cancel()

        #expect(login.discoveredServers.map(\.name) == ["Den"])
        #expect(login.discoveredServers.map(\.address.absoluteString) == [den.url.absoluteString])
    }

    @Test("Picking a server discovery found fills its address, over what was typed")
    func pickingADiscoveredServer() async throws {
        let den = FakeJellyfinServer(name: "Den")
        let world = try await AppWorld.launch(discovering: [den])
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = "typo.example"
        world.mount { await login.discoverServers() }
        try await world.until { login.discoveredServers.map(\.name) == ["Den"] }

        login.pick(login.discoveredServers[0])

        #expect(login.serverURLInput == den.url.absoluteString)
    }

    @Test("a server that comes up while the app is away is listed on login once the user is back")
    func returningToLoginRescansTheLAN() async throws {
        let den = FakeJellyfinServer(name: "Den")
        let attic = FakeJellyfinServer(name: "Attic")
        let world = try await AppWorld.launch(discovering: [den])
        let login = LoginViewModel(app: world.app)
        let discovery = Task { await login.discoverServers() }
        try await world.until { login.discoveredServers.map(\.name) == ["Den"] }

        world.background()
        try world.lanServerComesUp(attic)
        world.foreground()

        try await world.until { login.discoveredServers.map(\.name) == ["Den", "Attic"] }
        discovery.cancel()
    }

    /// The Local Network prompt is a system alert: answering it deactivates the scene and activates
    /// it again without ever backgrounding the app. That return has to rescan too.
    @Test("answering the Local Network prompt rescans the LAN, though the app never left the foreground")
    func activationWithoutBackgroundRescansTheLAN() async throws {
        let den = FakeJellyfinServer(name: "Den")
        let attic = FakeJellyfinServer(name: "Attic")
        let world = try await AppWorld.launch(discovering: [den])
        let login = LoginViewModel(app: world.app)
        let discovery = Task { await login.discoverServers() }
        try await world.until { login.discoveredServers.map(\.name) == ["Den"] }

        try world.lanServerComesUp(attic)
        world.foreground()

        try await world.until { login.discoveredServers.map(\.name) == ["Den", "Attic"] }
        discovery.cancel()
    }

    @Test("re-authenticating a known server keeps its address even when another server is on the LAN")
    func prefilledAddressBeatsDiscovery() async throws {
        let den = FakeJellyfinServer(name: "Den")
        let attic = FakeJellyfinServer(name: "Attic")
        let world = try await AppWorld.launch(discovering: [attic])
        let login = LoginViewModel(app: world.app, prefilledServerURL: den.url.absoluteString)

        let discovery = Task { await login.discoverServers() }
        try await world.until { !login.discoveredServers.isEmpty }
        discovery.cancel()

        #expect(login.serverURLInput == den.url.absoluteString)
    }
}
