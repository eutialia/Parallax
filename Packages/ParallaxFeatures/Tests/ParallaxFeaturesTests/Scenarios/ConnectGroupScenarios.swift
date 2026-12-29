import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// The groups the sign-in forms and the Connect screen list above their fields, and when they
/// are left out.
@MainActor
@Suite("Connect groups", .timeLimit(.minutes(1)))
struct ConnectGroupScenarios {
    @Test("the Jellyfin form lists no Discovered group until a server answers on the network, then lists it there")
    func jellyfinDiscoveredGroup() async throws {
        let den = FakeJellyfinServer(name: "Den")
        let world = try await AppWorld.launch(discovering: [den])
        let login = LoginViewModel(app: world.app)
        #expect(login.discoveredGroup == nil)

        world.mount { await login.discoverServers() }
        try await world.until { login.discoveredGroup != nil }

        let group = try #require(login.discoveredGroup)
        #expect(group.title == "Discovered")
        #expect(group.rows.map(\.name) == ["Den"])
    }

    @Test("the network share form lists no Discovered group until Bonjour sees a host, then lists it there and says its address works on this network only")
    func smbDiscoveredGroup() async throws {
        let world = try await AppWorld.launch()
        let add = world.app.makeSMBAddServer()
        world.mount { await add.discoverServers() }
        #expect(add.discoveredGroup == nil)

        world.advertiseSMB(["Attic"])
        try await world.until { add.discoveredGroup != nil }

        let group = try #require(add.discoveredGroup)
        #expect(group.title == "Discovered")
        #expect(group.footer == "These addresses only work on this network. To connect from elsewhere, like over a VPN, enter the server’s IP address or DNS name instead.")
        #expect(group.rows.map(\.host) == ["Attic.local"])
    }

    @Test("Connect lists a server whose sign-in was revoked under Signed Out, and says why")
    func signedOutGroup() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        den.revokeAllTokens()
        await world.relaunch()
        try await world.until { world.app.router.destination == .login }

        let group = try #require(SettingsViewModel(app: world.app).signedOutGroup)

        #expect(group.title == "Signed Out")
        #expect(group.footer == "Parallax still has these servers, but not a valid sign-in for them.")
        #expect(group.rows.map(\.title) == ["Den"])
    }

    @Test("a first run's Connect lists no Signed Out group")
    func noSignedOutGroup() async throws {
        let world = try await AppWorld.launch()

        #expect(SettingsViewModel(app: world.app).signedOutGroup == nil)
    }
}
