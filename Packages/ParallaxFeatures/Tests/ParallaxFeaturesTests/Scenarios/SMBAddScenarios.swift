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

    // Changed: the address was the server's name with `.local` after it, which no lookup finds for a
    // Mac: its name is "Ana's MacBook Pro" and its hostname is not.
    @Test("A Mac whose name is not its hostname is listed by its name, and picking it connects to the hostname and saves it")
    func aMacIsReachedAtItsHostname() async throws {
        let world = try await AppWorld.launch()
        world.nas.setShareListOutcome(.shares(Self.shares))
        let add = world.app.makeSMBAddServer()
        world.mount { await add.discoverServers() }
        world.advertiseSMB([SMBService(name: "Ana's MacBook Pro", target: .init(host: "Anas-MacBook-Pro.local.", port: 445))])
        try await world.until { !add.discoveredServers.isEmpty }

        #expect(add.discoveredServers.map(\.name) == ["Ana's MacBook Pro"])
        #expect(add.discoveredServers.map(\.host) == ["Anas-MacBook-Pro.local"])
        add.pick(add.discoveredServers[0])
        add.connect()
        try await world.until { add.showShareSelector }
        #expect(world.nas.signInHosts == ["Anas-MacBook-Pro.local"])
        add.toggleShare("Media")
        #expect(await add.save())

        #expect(await world.smbLibraries() == ["Anas-MacBook-Pro.local/Media"])
    }

    @Test("Picking a server that listens on another port fills the port after its hostname")
    func aServerOnAnotherPort() async throws {
        let world = try await AppWorld.launch()
        let add = world.app.makeSMBAddServer()
        world.mount { await add.discoverServers() }
        world.advertiseSMB([SMBService(name: "Attic", target: .init(host: "attic.local.", port: 4450))])
        try await world.until { !add.discoveredServers.isEmpty }

        add.pick(add.discoveredServers[0])

        #expect(add.host == "attic.local:4450")
    }

    @Test("A server is listed once Bonjour has its hostname, stays listed while a return to the form looks it up again, and leaves the list when it leaves the network")
    func aServerIsListedOnceItsHostnameIsKnown() async throws {
        let world = try await AppWorld.launch()
        let add = world.app.makeSMBAddServer()
        world.advertiseSMB(["Attic"])
        world.mount { await add.discoverServers() }
        try await world.until { add.discoveredServers.map(\.host) == ["Attic.local"] }

        world.background()
        // The browse the form had must not be the one that answers.
        world.smbBrowseFails()
        world.advertiseSMB([
            SMBService(name: "Cellar", target: .init(host: "cellar.local.", port: 445)),
            SMBService(name: "Basement", target: nil),
            SMBService(name: "Attic", target: nil),
        ])
        world.foreground()
        try await world.until { add.discoveredServers.map(\.host) == ["Attic.local", "cellar.local"] }

        world.advertiseSMB([SMBService(name: "Attic", target: .init(host: "attic-2.local.", port: 445))])
        try await world.until { add.discoveredServers.map(\.host) == ["attic-2.local"] }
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

        #expect(add.connectionError == "Couldn’t connect to nas.local. Check the host and credentials.")
        #expect(!add.showShareSelector)
        #expect(await world.smbLibraries() == [])
        #expect(world.app.router.destination == .login)
    }

    @Test("a host that never answers ends the connect after 10 seconds, saying it timed out")
    func silentHostTimesOut() async throws {
        let world = try await AppWorld.launch()
        let add = world.app.makeSMBAddServer()
        await world.nas.connectGate.close()

        add.host = "nas.local"
        add.connect()
        await world.nas.connectGate.awaitArrivals()
        try await world.clock.waitForSleep(dueIn: .seconds(10))
        #expect(world.clock.pendingSleeps.first == .seconds(10), "something can end the connect before the form gives up")
        #expect(add.isConnecting)
        world.clock.advance(by: .seconds(10))
        try await world.until { !add.isConnecting }

        #expect(add.connectionError == "Timed out. Check the host and try again.")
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
