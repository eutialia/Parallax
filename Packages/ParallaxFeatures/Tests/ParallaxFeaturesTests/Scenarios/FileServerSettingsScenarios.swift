import Foundation
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxJellyfin
import Testing

/// What a saved file server's settings page says, read from the model the page binds to.
@MainActor
@Suite("File server settings", .timeLimit(.minutes(1)))
struct FileServerSettingsScenarios {
    @Test("A NAS's page names it, its account and its address, and says it is connecting, then connected")
    func pageNamesTheServer() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setShareListOutcome(.shares([OfferedShare(name: "Media", comment: "")]))
        let settings = world.app.makeFileServerSettings(id: AppWorld.smbRef.id, data: AppWorld.smbRef.data)

        #expect(settings.title == "nas.local")
        #expect(settings.heroMeta == "SMB · nas.local")
        #expect(settings.accountText == "ana")
        #expect(settings.addressText == "smb://nas.local")
        #expect(settings.sharesTitle == "Shares")
        #expect(settings.loadState == .loading)
        #expect(settings.connection == .connecting)
        #expect(settings.connection.text == "Connecting…")
        #expect(settings.removeMessage == "nas.local will be removed from your libraries.")

        await settings.loadShares()
        #expect(settings.connection == .connected)
        #expect(settings.connection.text == "Connected")
    }

    @Test("A page whose shares cannot be listed says it can't connect, and focus goes to Retry")
    func pageThatCannotConnect() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setShareListOutcome(.fails(FileShareError.connectionLost))
        let settings = world.app.makeFileServerSettings(id: AppWorld.smbRef.id, data: AppWorld.smbRef.data)

        #expect(settings.focusTarget == nil)
        await settings.loadShares()

        #expect(settings.connection == .failed)
        #expect(settings.connection.text == "Can't connect")
        #expect(settings.focusTarget == .retry)
    }

    @Test("Shares the server stopped offering stay listed as unavailable after the live ones, and the footer says how to drop them")
    func unavailableSharesAreListedLast() async throws {
        let nas = SMBServerData(host: "nas.local", username: "ana", domain: "WORKGROUP", shares: ["Media", "Old"])
        let world = try await AppWorld.launch(savedSMB: [(nas, "hunter2")])
        world.nas.setShareListOutcome(.shares([
            OfferedShare(name: "Photos", comment: "Family"), OfferedShare(name: "Media", comment: ""),
        ]))
        let settings = world.app.makeFileServerSettings(id: makeSMBRef(nas).id, data: .smb(nas))
        await settings.loadShares()

        #expect(settings.rows.map(\.name) == ["Media", "Photos", "Old"])
        #expect(settings.rows.map(\.isSelected) == [true, false, true])
        #expect(settings.rows.map(\.subtitle) == [nil, "Family", "Unavailable on server"])
        #expect(settings.rows.map(\.accessibilityValue) == ["Enabled", "Disabled", "Unavailable"])
        #expect(settings.sharesFooter == "Choose which shares on this server appear as libraries in Parallax. Turn off an unavailable share to remove its library.")
        #expect(settings.emptyText == nil)
        #expect(settings.focusTarget == .row("Media"))

        settings.toggle("Old")
        #expect(settings.rows.map(\.name) == ["Media", "Photos"])
        #expect(settings.sharesFooter == "Choose which shares on this server appear as libraries in Parallax.")
    }

    @Test("A server that offers nothing still lists the share picked on it, as unavailable, and focus goes to it")
    func onlyAnUnavailableShare() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setShareListOutcome(.shares([]))
        let settings = world.app.makeFileServerSettings(id: AppWorld.smbRef.id, data: AppWorld.smbRef.data)
        await settings.loadShares()

        #expect(settings.rows.map(\.name) == ["Media"])
        #expect(settings.rows.map(\.isUnavailable) == [true])
        #expect(settings.emptyText == nil)
        #expect(settings.focusTarget == .row("Media"))
    }

    @Test("A server that offers nothing and has nothing picked says no folders were found, and nothing takes focus")
    func nothingOffered() async throws {
        let server = FakeWebDAVServer()
        server.allowAnonymous()
        let dav = WebDAVServerData(address: server.address, username: "", folders: [])
        let world = try await AppWorld.launch(savedWebDAV: [(dav, "")])
        let ref = AppWorld.webDAVRef(dav)
        let settings = world.app.makeFileServerSettings(id: ref.id, data: ref.data)

        #expect(settings.accountText == "Guest")
        #expect(settings.sharesTitle == "Folders")
        #expect(settings.addressText == server.address.absoluteString)
        await settings.loadShares()
        guard case .loaded = settings.loadState else {
            Issue.record("load state \(settings.loadState)")
            return
        }
        #expect(settings.rows.isEmpty)
        #expect(settings.emptyText == "No folders found on this server.")
        #expect(settings.focusTarget == nil)
    }

    // Changed: both pages, their rows and their remove prompts read `dav.example`.
    @Test("Two WebDAV servers on one host are told apart by their address")
    func twoFoldersOnOneHost() async throws {
        let films = WebDAVServerData(address: URL(string: "https://dav.example/films/")!, username: "ana", folders: ["Noir"])
        let shows = WebDAVServerData(address: URL(string: "https://dav.example:8443/shows/")!, username: "ana", folders: ["Drama"])
        let root = WebDAVServerData(address: URL(string: "https://dav.example/")!, username: "ana", folders: ["All"])
        let world = try await AppWorld.launch(savedWebDAV: [(films, "pw"), (shows, "pw"), (root, "pw")])

        let titles = [films, shows, root].map { data in
            let ref = AppWorld.webDAVRef(data)
            return world.app.makeFileServerSettings(id: ref.id, data: ref.data).title
        }
        #expect(titles == ["dav.example/films", "dav.example:8443/shows", "dav.example"])
        let filmsSettings = world.app.makeFileServerSettings(id: AppWorld.webDAVRef(films).id, data: .webdav(films))
        #expect(filmsSettings.heroMeta == "WebDAV · dav.example/films")
        #expect(filmsSettings.removeMessage == "dav.example/films will be removed from your libraries.")
    }
}
