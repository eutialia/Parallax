import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfin
import Testing

@MainActor
@Suite("SMB add and remove", .timeLimit(.minutes(1)))
struct SMBAddScenarios {
    private static let shares = [
        OfferedShare(name: "Media", comment: "Movies & TV"),
        OfferedShare(name: "Photos", comment: ""),
        OfferedShare(name: "Backups", comment: ""),
    ]

    @Test("adding a discovered NAS from login lists its shares, saves the two picked, and lands on home with them as libraries")
    func addingANASSavesThePickedShares() async throws {
        let world = try await AppWorld.launch()
        world.nas.acceptOnly(password: "hunter2")
        world.nas.setShareListOutcome(.shares(Self.shares))
        let add = world.app.makeSMBAddServer()

        let discovery = Task { await add.discoverServers() }
        world.advertiseSMB(["Attic"])
        try await world.until { add.discoveredServers.map(\.host) == ["Attic.local"] }
        add.pick(add.discoveredServers[0])
        discovery.cancel()
        add.username = "ana"
        add.password = "hunter2"
        add.connect()
        try await world.until { add.showShareSelector }

        #expect(add.discoveredShares.map(\.name) == ["Backups", "Media", "Photos"])
        add.toggleShare("Photos")
        add.toggleShare("Media")
        #expect(await add.save())
        #expect(world.app.router.destination == .home)
        #expect(await world.smbLibraries() == ["Attic.local/Media", "Attic.local/Photos"])
    }

    @Test("a Bonjour browse that failed while the app was away starts again on return, and a NAS that came up meanwhile is listed")
    func returningToTheFormRestartsAFailedBrowse() async throws {
        let world = try await AppWorld.launch()
        let add = world.app.makeSMBAddServer()
        world.advertiseSMB(["Attic"])
        let discovery = Task { await add.discoverServers() }
        try await world.until { add.discoveredServers.map(\.host) == ["Attic.local"] }

        world.background()
        world.smbBrowseFails()
        world.advertiseSMB(["Attic", "Basement"])
        world.foreground()

        try await world.until { add.discoveredServers.map(\.host) == ["Attic.local", "Basement.local"] }
        discovery.cancel()
    }

    @Test("returning to the form while its browse still runs starts a fresh one in its place, and keeps the hosts listed")
    func returningWithALiveBrowseKeepsItsRows() async throws {
        let world = try await AppWorld.launch()
        let add = world.app.makeSMBAddServer()
        world.advertiseSMB(["Attic"])
        let discovery = Task { await add.discoverServers() }
        try await world.until { add.discoveredServers.map(\.host) == ["Attic.local"] }

        world.background()
        world.foreground()
        try await world.until { () async in world.smbBrowsesStarted == 2 && world.smbBrowses == 1 }

        #expect(add.discoveredServers.map(\.host) == ["Attic.local"])
        discovery.cancel()
    }

    @Test("Reopening the server picker as the closed one winds down keeps one browse running, which stops when the picker closes")
    func reopenedPickerKeepsOneBrowse() async throws {
        let world = try await AppWorld.launch()
        let add = world.app.makeSMBAddServer()
        world.advertiseSMB(["Attic"])
        let closed = Task { await add.discoverServers() }
        try await world.until { add.discoveredServers.map(\.host) == ["Attic.local"] }
        closed.cancel()
        await closed.value

        let reopened = Task { await add.discoverServers() }
        world.advertiseSMB(["Attic", "Basement"])
        try await world.until { add.discoveredServers.map(\.host) == ["Attic.local", "Basement.local"] }
        try await world.until { () async in world.smbBrowses == 1 }
        reopened.cancel()
        await reopened.value

        try await world.until { () async in world.smbBrowses == 0 }
    }

    // The form's own close lands its stop before a reopen starts, so this drives the shared browser
    // the way two forms would if one started before the other's stopped browse had wound down.
    @Test("A browse stopped and started again before the stopped one winds down keeps the new one running until it is stopped")
    func restartedBrowseOutlivesTheStoppedOne() async throws {
        let world = try await AppWorld.launch()
        let discovery = world.app.services.smbDiscovery
        world.advertiseSMB(["Attic"])
        discovery.start()
        discovery.stop()
        discovery.start()

        world.advertiseSMB(["Attic", "Basement"])
        try await world.until { discovery.discovered.map(\.host) == ["Attic.local", "Basement.local"] }
        discovery.stop()

        try await world.until { () async in world.smbBrowses == 0 }
    }

    @Test("a wrong password on connect says the server refused and saves nothing")
    func wrongPasswordSavesNothing() async throws {
        let world = try await AppWorld.launch()
        world.nas.acceptOnly(password: "hunter2")
        world.nas.setShareListOutcome(.shares(Self.shares))
        let add = world.app.makeSMBAddServer()

        add.host = " nas.local "
        add.username = "ana"
        add.password = "hunter3"
        add.connect()
        try await world.until { !add.isConnecting }

        #expect(add.connectionError == "Couldn't connect to nas.local. Check the host and credentials.")
        #expect(!add.showShareSelector)
        #expect(await world.smbLibraries() == [])
        #expect(world.app.router.destination == .login)
    }

    @Test("a host that never answers ends the connect at the sign-in's 20-second deadline, saying it couldn't connect")
    func silentHostTimesOut() async throws {
        let world = try await AppWorld.launch()
        let add = world.app.makeSMBAddServer()
        await world.nas.connectGate.close()

        add.host = "nas.local"
        add.connect()
        await world.nas.connectGate.awaitArrivals()
        try await world.clock.waitForSleep(dueIn: .seconds(20))
        #expect(world.clock.pendingSleeps.first == .seconds(20), "something can end the connect before the sign-in's deadline")
        #expect(add.isConnecting)
        world.clock.advance(by: .seconds(20))
        try await world.until { !add.isConnecting }

        #expect(add.connectionError == "Couldn't connect to nas.local. Check the host and credentials.")
        #expect(!add.showShareSelector)
        await world.nas.connectGate.open()
    }

    @Test("removing the only NAS drops its libraries and its saved shares, and returns to login")
    func removingTheNASDropsItsLibraries() async throws {
        let nas = SMBServerData(host: "nas.local", username: "ana", domain: "WORKGROUP", shares: ["Media", "Photos"])
        let world = try await AppWorld.launch(savedSMB: [(nas, "hunter2")])
        #expect(world.app.router.destination == .home)
        #expect(await world.smbLibraries() == ["nas.local/Media", "nas.local/Photos"])

        let settings = world.app.makeFileServerSettings(id: makeSMBRef(nas).id, data: .smb(nas))
        await settings.remove()

        #expect(await world.smbLibraries() == [])
        #expect(world.app.router.destination == .login)
    }
}
