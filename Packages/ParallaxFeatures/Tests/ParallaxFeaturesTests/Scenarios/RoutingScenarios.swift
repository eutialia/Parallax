import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

/// What a change of sources does to the rest of the app, asserted the moment the change returns:
/// a step the user takes right after must find it already in place.
@MainActor
@Suite("Routing", .timeLimit(.minutes(1)))
struct RoutingScenarios {
    @Test("signing out of the last server lands on login with Home and the library list already empty")
    func loginClearsHomeAndLibraries() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films").watch("Heat", minutes: 40)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        #expect(world.continueWatching == ["Heat"])
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        await settings.signOut(try #require(settings.sessions.first))

        #expect(world.app.router.destination == .login)
        #expect(world.app.home == nil)
        #expect(world.sidebar.isEmpty)
        #expect(world.app.libraries.isResolving)
        #expect(!world.app.isContentReady)
        #expect(world.app.launchGate.isFinished)
    }

    @Test("adding a first SMB server from login re-arms the launch reveal, and the reveal opens without waiting out its timeout")
    func firstSMBAddRevealsWithoutTheTimeout() async throws {
        let world = try await AppWorld.launch()
        try await world.until { world.app.launchGate.isFinished }
        world.nas.acceptOnly(password: "hunter2")
        world.nas.setShareListOutcome(.shares([OfferedShare(name: "Media", comment: "")]))
        let add = world.app.makeSMBAddServer()
        add.host = "nas.local"
        add.username = "ana"
        add.password = "hunter2"
        add.connect()
        try await world.until { add.showShareSelector }
        add.toggleShare("Media")

        #expect(await add.save())

        #expect(world.app.router.destination == .home)
        #expect(!world.app.launchGate.isFinished)
        world.showLaunchStage()
        try await world.openHome()
        #expect(world.app.launchGate.releasedAtRawTime != nil)
        #expect(world.app.isContentReady)
    }

    @Test("playing on the remaining server right after the active one signs out keeps that player open")
    func playRightAfterASwitchStaysOpen() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("Alien", in: "Movies")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        let atticSession = try await world.session(on: attic)
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        await settings.signOut(try #require(settings.sessions.first { $0.serverName == "Den" }))
        world.app.playback.play(ItemID(rawValue: attic.itemID(of: "Alien")), in: atticSession)
        try await world.openHome()

        #expect(world.app.router.activeServerID == ServerID(rawValue: attic.id))
        #expect(world.playRequest == AppWorld.PlayRequest(item: attic.itemID(of: "Alien"), server: "Attic", fromBeginning: false))
    }

    @Test("a video from a server that stays signed in keeps playing when the active server signs out")
    func playerOnALiveServerSurvivesTheSwitch() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("Alien", in: "Movies", minutes: 117)
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        world.app.playback.play(ItemID(rawValue: attic.itemID(of: "Alien")), in: try await world.session(on: attic))
        try await world.openPlayer()
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        await settings.signOut(try #require(settings.sessions.first { $0.serverName == "Den" }))
        try await world.openHome()

        #expect(world.app.router.activeServerID == ServerID(rawValue: attic.id))
        #expect(world.playRequest == AppWorld.PlayRequest(item: attic.itemID(of: "Alien"), server: "Attic", fromBeginning: false))
        #expect(world.engine.isPlayingNow)
    }

    @Test("signing out the active server re-closes the launch reveal until the next server's Home and library list settle")
    func switchingServersRearmsTheReveal() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies").movie("Alien", in: "Movies")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")], launchReveal: .homeAndLibraries)
        try await world.openHome()
        #expect(world.app.isContentReady)
        attic.holdResponses(to: .libraryList)
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        await settings.signOut(try #require(settings.sessions.first { $0.serverName == "Den" }))

        #expect(world.app.router.activeServerID == ServerID(rawValue: attic.id))
        #expect(!world.app.isContentReady)
        attic.releaseResponses()
        try await world.openHome()
        #expect(world.app.isContentReady)
    }

    @Test("a second server signed in lists its libraries at once, and the first stays the active one")
    func secondServerListsItsLibraries() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo", password: "pw").library("Movies")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let login = LoginViewModel(app: world.app)
        login.serverURLInput = attic.url.absoluteString
        login.username = "bo"
        login.password = "pw"

        await login.submit()

        try await world.until {
            world.sidebar == [
                AppWorld.SidebarSection(title: "Den", libraries: ["Films"]),
                AppWorld.SidebarSection(title: "Attic", libraries: ["Movies"]),
            ]
        }
        #expect(world.app.router.activeServerID == ServerID(rawValue: den.id))
    }

    @Test("signing out a server that isn't the active one drops its libraries from the list")
    func signingOutAnotherServerDropsItsLibraries() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").library("Movies")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        try await world.openHome()
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        await settings.signOut(try #require(settings.sessions.first { $0.serverName == "Attic" }))

        try await world.until { world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films"])] }
        #expect(world.app.router.activeServerID == ServerID(rawValue: den.id))
    }

    @Test("a saved SMB server alone opens Home with its share listed and no Jellyfin server active")
    func smbOnlyOpensHome() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])

        try await world.openHome()

        #expect(world.app.router.destination == .home)
        #expect(world.app.router.activeServerID == nil)
        #expect(world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Media"])])
    }

    @Test("signing out the last Jellyfin server with an SMB server left keeps Home and Settings open, and signing out of everything closes Settings")
    func settingsStaysWhileASourceRemains() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")], savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.openHome()
        world.app.router.presentingSettings = true
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        await settings.signOut(try #require(settings.sessions.first))
        #expect(world.app.router.destination == .home)
        #expect(world.app.router.activeServerID == nil)
        #expect(world.app.router.presentingSettings)
        try await world.until { world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Media"])] }

        let fileServers = world.app.makeFileServerSettings(id: AppWorld.smbRef.id, data: AppWorld.smbRef.data)
        await fileServers.remove()
        #expect(world.app.router.destination == .login)
        #expect(!world.app.router.presentingSettings)
    }

    @Test("cold launch keeps the tab host mounted across bootstrap, while switching or signing out the active server, or signing in again to any listed one, restarts it")
    func tabHostRestarts() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").user("eve").library("Films")
        let attic = FakeJellyfinServer(name: "Attic").user("bo").user("dee").library("Movies")
        let cellar = FakeJellyfinServer(name: "Cellar").user("cy").library("Shows")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo"), (cellar, "cy")])
        try await world.openHome()

        #expect(world.app.router.activeServerID == ServerID(rawValue: den.id))
        #expect(world.app.router.tabRemountGeneration == 0)

        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        // A `.home → .home` source update that keeps the same active server must not remount tabs.
        await settings.signOut(try #require(settings.sessions.first { $0.serverName == "Cellar" }))
        #expect(world.app.router.activeServerID == ServerID(rawValue: den.id))
        #expect(world.app.router.tabRemountGeneration == 0)

        // Signing out the active server changes `activeServerID` and remounts the tab host.
        await settings.signOut(try #require(settings.sessions.first { $0.serverName == "Den" }))
        #expect(world.app.router.activeServerID == ServerID(rawValue: attic.id))
        #expect(world.app.router.tabRemountGeneration == 1)

        // A server that was not listed opens no page anew; one that was has pages open on its old account.
        try await world.app.signIn(server: den.url, username: "ana", password: "")
        #expect(world.app.router.tabRemountGeneration == 1)
        try await world.app.signIn(server: den.url, username: "eve", password: "")
        #expect(world.app.router.activeServerID == ServerID(rawValue: attic.id))
        #expect(world.app.router.tabRemountGeneration == 2)
        try await world.app.signIn(server: attic.url, username: "dee", password: "")
        #expect(world.app.router.tabRemountGeneration == 3)
    }
}
