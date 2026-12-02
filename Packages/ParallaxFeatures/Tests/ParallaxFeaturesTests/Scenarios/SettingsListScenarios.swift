import Foundation
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

/// What the settings list and the logged-out Connect screen show of the saved servers, read from
/// the model both bind to.
@MainActor
@Suite("Settings list", .timeLimit(.minutes(1)))
struct SettingsListScenarios {
    @Test("The list names each signed-in, signed-out and file server, with its kind and host")
    func listNamesEveryServer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let attic = FakeJellyfinServer(name: "Attic").user("bo")
        let dav = WebDAVServerData(address: URL(string: "https://dav.example/films/")!, username: "ana", folders: ["Noir", "Drama"])
        let world = try await AppWorld.launch(
            signedIn: [(den, "ana"), (attic, "bo")],
            savedSMB: [(AppWorld.smbServer, "hunter2")],
            savedWebDAV: [(dav, "pw")]
        )
        attic.revokeAllTokens()
        await world.relaunch()
        try await world.until {
            await world.serverRows() == [
                AppWorld.ServerRow(name: "Den", signedIn: true),
                AppWorld.ServerRow(name: "Attic", signedIn: false),
            ]
        }

        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        #expect(settings.jellyfinRows.map(\.title) == ["Den"])
        #expect(settings.jellyfinRows.map(\.subtitle) == ["Jellyfin · \(den.url.host()!)"])
        #expect(settings.jellyfinRows.map(\.shortSubtitle) == ["Jellyfin"])
        let signedOut = try #require(settings.signedOutRows.first)
        #expect(settings.signedOutRows.count == 1)
        #expect(signedOut.title == "Attic")
        #expect(signedOut.subtitle == "Jellyfin · \(attic.url.host()!) · Signed out")
        #expect(signedOut.shortSubtitle == "Jellyfin · Signed out")
        #expect(signedOut.signInAddress == attic.url.absoluteString)
        #expect(signedOut.promptTitle == "Signed out of Attic")
        #expect(signedOut.promptMessage == "Parallax is signed out of \(attic.url.host()!). Sign in again to restore this server, or remove it.")
        #expect(settings.fileServerRows.map(\.title) == ["nas.local", "dav.example/films"])
        #expect(settings.fileServerRows.map(\.subtitle) == ["SMB · 1 share", "WebDAV · 2 folders"])
        #expect(settings.fileServerRows.map(\.systemImage) == ["externaldrive.badge.wifi", "globe"])
    }

    @Test("Tapping a server in the list opens that server's own page")
    func rowsOpenTheirServersPage() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let attic = FakeJellyfinServer(name: "Attic").user("bo")
        let dav = WebDAVServerData(address: URL(string: "https://dav.example/films/")!, username: "cy", folders: ["Noir"])
        let world = try await AppWorld.launch(
            signedIn: [(den, "ana"), (attic, "bo")],
            savedSMB: [(AppWorld.smbServer, "hunter2")],
            savedWebDAV: [(dav, "pw")]
        )
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        let jellyfinPages = settings.jellyfinRows.map { ServerSettingsModel(session: $0.session, app: world.app) }
        let pageByRow = Dictionary(uniqueKeysWithValues: zip(settings.jellyfinRows.map(\.title), jellyfinPages.map(\.heroMeta)))
        #expect(pageByRow == ["Den": "Jellyfin · ana", "Attic": "Jellyfin · bo"])
        let filePages = settings.fileServerRows.map { world.app.makeFileServerSettings(id: $0.ref.id, data: $0.ref.data) }
        #expect(filePages.map(\.accountText) == ["ana", "cy"])
        #expect(filePages.map(\.addressText) == ["smb://nas.local", "https://dav.example/films/"])
    }

    @Test("Removing a signed-out server drops it from the list, and the signed-in one stays active")
    func removingASignedOutServer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let attic = FakeJellyfinServer(name: "Attic").user("bo")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        attic.revokeAllTokens()
        await world.relaunch()
        try await world.until {
            await world.serverRows() == [
                AppWorld.ServerRow(name: "Den", signedIn: true),
                AppWorld.ServerRow(name: "Attic", signedIn: false),
            ]
        }
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()
        let signedOut = try #require(settings.signedOutRows.first)

        await settings.removeSignedOutServer(signedOut.id)

        #expect(settings.signedOutRows.isEmpty)
        #expect(settings.jellyfinRows.map(\.title) == ["Den"])
        #expect(await world.serverRows() == [AppWorld.ServerRow(name: "Den", signedIn: true)])
        #expect(world.app.router.destination == .home)
        #expect(world.app.router.activeServerID == ServerID(rawValue: den.id))
    }

    @Test("Removing the only server, signed out, from Connect leaves a first run's greeting")
    func removingTheOnlySignedOutServer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        den.revokeAllTokens()
        await world.relaunch()
        try await world.until { world.app.router.destination == .login }
        let connect = SettingsViewModel(app: world.app)
        let signedOut = try #require(connect.signedOutRows.first)

        await connect.removeSignedOutServer(signedOut.id)

        #expect(connect.signedOutRows.isEmpty)
        #expect(connect.connectSubtitle == "Choose how to connect")
        #expect(await world.serverRows() == [])
        #expect(world.app.router.destination == .login)
    }

    @Test("A second server added from Settings joins the list and its libraries join the library list, and the first stays active")
    func addingASecondServer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Movies")
        let attic = FakeJellyfinServer(name: "Attic").user("bo", password: "pw").library("Shows", of: .shows)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let settings = SettingsViewModel(app: world.app)
        var signedIn = false
        let login = LoginViewModel(app: world.app, onSignedIn: { signedIn = true })
        login.serverURLInput = attic.url.absoluteString
        login.username = "bo"
        login.password = "pw"
        await login.submit()
        #expect(signedIn)

        await settings.didAddServer()

        #expect(settings.jellyfinRows.map(\.title).sorted() == ["Attic", "Den"])
        #expect(world.app.router.activeServerID == ServerID(rawValue: den.id))
        try await world.until { world.sidebar.flatMap(\.libraries).sorted() == ["Movies", "Shows"] }
    }

    // Changed: the Connect screen opened greeting a first run, then changed its line and grew a
    // Signed Out group once the saved servers were read.
    @Test("Arriving at Connect because the only server's token was revoked offers that server at once, and says how to get back")
    func connectKnowsTheSignedOutServerAtOnce() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        den.revokeAllTokens()
        await world.relaunch()
        try await world.until { world.app.router.destination == .login }

        let connect = SettingsViewModel(app: world.app)

        #expect(connect.signedOutRows.map(\.title) == ["Den"])
        #expect(connect.connectSubtitle == "Sign back in, or add another source")
    }

    @Test("About names the app with its version and build")
    func aboutVersion() async throws {
        let world = try await AppWorld.launch()

        #expect(world.app.versionText == "Parallax 1.0 (1)")
    }

    @Test("A first run's Connect screen greets, with nothing signed out")
    func firstRunConnect() async throws {
        let world = try await AppWorld.launch()
        let connect = SettingsViewModel(app: world.app)

        #expect(connect.signedOutRows.isEmpty)
        #expect(connect.connectSubtitle == "Choose how to connect")
    }

    @Test("Removing a file server from its page drops its row from the list and its libraries at once")
    func removedFileServerLeavesTheList() async throws {
        let keep = SMBServerData(host: "keep.local", username: "ana", domain: "WORKGROUP", shares: ["Media"])
        let drop = SMBServerData(host: "drop.local", username: "ana", domain: "WORKGROUP", shares: ["Media"])
        let world = try await AppWorld.launch(savedSMB: [(keep, "pw"), (drop, "pw")])
        let settings = SettingsViewModel(app: world.app)
        #expect(settings.fileServerRows.map(\.title) == ["keep.local", "drop.local"])

        let ref = makeSMBRef(drop)
        await world.app.makeFileServerSettings(id: ref.id, data: ref.data).remove()
        await settings.refresh()

        #expect(settings.fileServerRows.map(\.title) == ["keep.local"])
        #expect(await world.smbLibraries() == ["keep.local/Media"])
    }
}
