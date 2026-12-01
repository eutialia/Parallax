import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Launch", .timeLimit(.minutes(1)))
struct LaunchScenarios {
    @Test("a cold launch with no saved server lands on login and cuts the launch story")
    func coldLaunchWithoutServerLandsOnLogin() async throws {
        let world = try await AppWorld.launch()

        #expect(world.app.router.destination == .login)
        try await world.until { world.app.launchGate.isFinished }
    }

    @Test("a launch with a saved, signed-in Jellyfin server lands on home under the launch story")
    func savedServerLandsOnHome() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])

        #expect(world.app.router.destination == .home)
        #expect(world.app.router.activeServerID == ServerID(rawValue: den.id))
        #expect(!world.app.launchGate.isFinished)
    }

    @Test("a cold launch with a saved server keeps the library list loading, not empty, until the server answers")
    func coldLaunchListLoadsInsteadOfEmpty() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        den.holdResponses(to: .libraryList)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.until { den.heldResponseCount == 1 }

        #expect(world.app.libraries.screen == .resolving)
        #expect(world.sidebar.isEmpty)

        den.releaseResponses()
        try await world.openHome()
        #expect(!world.app.libraries.isResolving)
        #expect(world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films"])])
    }

    @Test("a relaunch shows neither login nor Home until it has read the saved servers back, then opens Home")
    func relaunchWaitsForTheSavedServers() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        world.keychainIsSlowToUnlock(for: ServerID(rawValue: den.id))

        let relaunching = Task { await world.relaunch() }
        try await world.until { () async in world.keychainIsUnlocking }
        #expect(world.app.router.destination == .bootstrapping)

        world.keychainUnlocks()
        await relaunching.value
        #expect(world.app.router.destination == .home)
    }

    @Test("on Apple TV a relaunch with only the library list cached opens the reveal onto the tabs, not the spinner")
    func tvRevealOnCachedLibrariesShowsTheTabs() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")], launchReveal: .homeAndLibraries)
        try await world.openHome()
        #expect(world.continueWatching.isEmpty)

        den.holdResponses()
        await world.relaunch()
        try await world.until { world.app.launchGate.releasedAtRawTime != nil }

        #expect(world.app.isContentReady)
        #expect(world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films"])])
        try await world.until { world.app.home?.state == .loading }

        den.releaseResponses()
        try await world.openHome()
    }

    @Test("when content never settles, the launch reveal opens after 15 seconds")
    func revealOpensWhenContentNeverSettles() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.showLaunchStage()
        try await world.clock.waitForSleep(dueIn: .seconds(15))
        #expect(world.clock.pendingSleeps.first == .seconds(15), "something can open the reveal before the watchdog")

        world.clock.advance(by: .seconds(15))
        try await world.until { world.app.launchGate.releasedAtRawTime != nil }
    }

    @Test("the launch stage stays up over the loaded Home until its reveal has played out, then comes down, and a frame drawn after that keeps it down")
    func stageComesDownOnceTheRevealPlaysOut() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let gate = world.app.launchGate
        world.showLaunchStage()
        try await world.openHome()
        let released = try #require(gate.releasedAtRawTime)
        #expect(!LaunchClock.isComplete(elapsed: 1, releasedAtRawTime: released))
        #expect(!gate.isFinished)

        #expect(LaunchClock.isComplete(elapsed: 3, releasedAtRawTime: released))
        gate.finish()
        #expect(gate.isFinished)
        gate.finish()

        #expect(gate.isFinished)
        #expect(gate.releasedAtRawTime == released)
    }

    @Test("landing on login while the launch stage still waits for Home takes the stage down at once and stops its 15-second watchdog")
    func loginMidHoldTakesTheStageDown() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        den.holdResponses(to: .libraryList)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")], launchReveal: .homeAndLibraries)
        world.showLaunchStage()
        try await world.clock.waitForSleep(dueIn: .seconds(15))
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        await settings.signOut(try #require(settings.sessions.first))

        #expect(world.app.launchGate.isFinished)
        try await world.until { () async in !world.clock.pendingSleeps.contains(.seconds(15)) }
        #expect(world.app.launchGate.releasedAtRawTime == nil)
    }

    @Test("closing the app while the launch is still loading does not open the reveal")
    func cancellingTheLaunchDoesNotFireTheWatchdog() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.showLaunchStage()
        try await world.clock.waitForSleep(dueIn: .seconds(15))

        await world.quit()

        #expect(world.clock.pendingSleeps == [], "the watchdog outlived the app")
        #expect(world.app.launchGate.releasedAtRawTime == nil)
    }

    @Test("a relaunch onto a cached Home opens straight onto it with no launch story, and its content settling plays none")
    func cachedHomeSkipsTheStory() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films").watch("Heat", minutes: 40)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()

        await world.relaunch()
        #expect(world.app.launchGate.isFinished)
        try await world.openHome()

        #expect(world.app.launchGate.isFinished)
        #expect(world.app.launchGate.releasedAtRawTime == nil)
    }

    @Test("the launch story's clock starts at its first frame, not at launch, and a later frame does not restart it")
    func storyClockStartsAtTheFirstFrame() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        den.holdResponses()
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])

        world.clock.advance(by: .seconds(2))
        world.showLaunchStage()
        world.clock.advance(by: .seconds(1))
        world.showLaunchStage()
        world.clock.advance(by: .seconds(2))
        den.releaseResponses()
        try await world.openHome()

        #expect(world.app.launchGate.releasedAtRawTime == LaunchClock.rawTime(elapsed: 3))
        #expect(world.app.launchGate.startDate == AppWorld.wallClockOrigin.addingTimeInterval(2))
    }

    @Test("content that settles before the launch story's first frame opens it from the very start")
    func contentBeforeTheFirstFrame() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.clock.advance(by: .seconds(1))

        try await world.openHome()
        world.showLaunchStage()

        #expect(world.app.launchGate.releasedAtRawTime == 0)
    }

    @Test("signing back in after signing out plays the launch story again from its first frame")
    func signingBackInReplaysTheStory() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "pw").library("Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.showLaunchStage()
        try await world.openHome()
        #expect(world.app.launchGate.releasedAtRawTime != nil)
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()
        await settings.signOut(try #require(settings.sessions.first))
        #expect(world.app.launchGate.isFinished)

        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.username = "ana"
        login.password = "pw"
        await login.submit()

        #expect(!world.app.launchGate.isFinished)
        #expect(!world.app.launchGate.stageBegan)
        #expect(world.app.launchGate.releasedAtRawTime == nil)
    }
}
