import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// What the Quick Connect screen offers besides its status line: the note under a code, and the
/// button that starts over.
@MainActor
@Suite("Quick Connect screen", .timeLimit(.minutes(1)))
struct QuickConnectScreenScenarios {
    @Test("a code on screen says it is waiting for approval, and offers no Try Again")
    func aCodeWaitsForApproval() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch()
        let quickConnect = Self.quickConnect(on: den, in: world)
        #expect(quickConnect.approvalNote == nil)

        world.mount { await quickConnect.consume(serverURLInput: den.url.absoluteString) }
        try await world.until { quickConnect.uiState == .showingCode("100001") }

        #expect(quickConnect.approvalNote == "Waiting for approval…")
        #expect(!quickConnect.offersRetry)
    }

    @Test("a server with Quick Connect turned off offers Try Again, and no waiting note")
    func aFailureOffersTryAgain() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        den.turnOffQuickConnect()
        let world = try await AppWorld.launch()
        let quickConnect = Self.quickConnect(on: den, in: world)

        await quickConnect.consume(serverURLInput: den.url.absoluteString)

        #expect(quickConnect.offersRetry)
        #expect(RetryWords.title == "Try Again")
        #expect(quickConnect.approvalNote == nil)
    }

    @Test("Quick Connect says it is getting a code while it reaches the server and while the server makes one, then shows the code")
    func gettingACode() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch()
        let quickConnect = Self.quickConnect(on: den, in: world)
        #expect(quickConnect.uiState == .idle)
        #expect(quickConnect.statusText == "Getting a code from your server…")
        den.holdResponses()

        world.mount { await quickConnect.consume(serverURLInput: den.url.absoluteString) }
        try await world.until { quickConnect.uiState == .starting && den.heldResponseCount > 0 }
        #expect(quickConnect.statusText == "Getting a code from your server…")

        den.answerHeldResponses()
        try await world.until { quickConnect.uiState == .awaitingCode && den.heldResponseCount > 0 }
        #expect(quickConnect.statusText == "Getting a code from your server…")
        #expect(quickConnect.approvalNote == nil)
        #expect(!quickConnect.offersRetry)

        den.releaseResponses()
        try await world.until { quickConnect.uiState == .showingCode("100001") }
    }

    @Test("Use Quick Connect is offered once a server address is typed, and Use Password Instead returns to a form that still signs in")
    func switchingToQuickConnectAndBack() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let world = try await AppWorld.launch()
        let login = LoginViewModel(app: world.app)
        #expect(login.mode == .password)
        #expect(!login.canUseQuickConnect)
        login.serverURLInput = "  "
        #expect(!login.canUseQuickConnect)
        login.serverURLInput = den.url.absoluteString
        #expect(login.canUseQuickConnect)

        login.switchToQuickConnect()
        #expect(login.mode == .quickConnect)
        login.switchToPassword()
        #expect(login.mode == .password)

        login.username = "ana"
        login.password = "hunter2"
        await login.submit()
        #expect(world.app.router.destination == .home)
    }

    private static func quickConnect(on den: FakeJellyfinServer, in world: AppWorld) -> QuickConnectViewModel {
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.switchToQuickConnect()
        return login.makeQuickConnectModel()
    }
}
