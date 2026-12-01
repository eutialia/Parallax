import Foundation
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxJellyfin
import Testing

/// How a connect in progress is stopped: the form's Cancel, or leaving the form.
enum ConnectStop: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case cancel = "Cancel"
    case leavingTheForm = "leaving the form"

    var testDescription: String { rawValue }
}

/// What the add-server forms, their pickers and the password form say and offer, read from the
/// models the views bind to.
@MainActor
@Suite("File server forms", .timeLimit(.minutes(1)))
struct FileServerFormScenarios {
    // Changed: tvOS showed no footer under the address, so nothing said an http password is sent in
    // the clear.
    @Test("The WebDAV address footer explains the address, and warns when the password would cross the network unencrypted")
    func webDAVAddressFooter() async throws {
        let world = try await AppWorld.launch()
        let add = world.app.makeWebDAVAddServer()

        #expect(add.serverFooter == "The address of the folder to open. Without https:// or http://, https is used.")
        add.address = "http://dav.example/films"
        #expect(add.serverFooter == "This address uses http, so the password crosses the network unencrypted.")
        add.address = "dav.example/films"
        #expect(add.serverFooter == "The address of the folder to open. Without https:// or http://, https is used.")
    }

    @Test("The WebDAV form's one button reads Connect, is off until an address is typed, and turns into Cancel while connecting")
    func webDAVConnectButton() async throws {
        let dav = FakeWebDAVServer()
        ["Movies", "Shows"].forEach { dav.addFolder($0) }
        let world = try await AppWorld.launch()
        let add = world.app.makeWebDAVAddServer()

        #expect(add.primaryTitle == "Connect")
        #expect(!add.isPrimaryEnabled)
        add.submitIfReady()
        #expect(!add.isConnecting)

        add.address = dav.address.absoluteString
        add.username = "viewer"
        add.password = "viewer-pass"
        #expect(add.isPrimaryEnabled)
        add.primaryAction()
        #expect(add.primaryTitle == "Cancel")
        #expect(add.isPrimaryEnabled)
        try await world.until { add.showFolderSelector }
        #expect(add.primaryTitle == "Connect")

        #expect(add.folderRows.map(\.name) == ["Movies", "Shows"])
        #expect(add.addButtonTitle == "Add Folders")
        #expect(!add.canSave)
        add.toggleFolder("Shows")
        #expect(add.addButtonTitle == "Add 1 Folder")
        #expect(add.folderRows.map(\.isSelected) == [false, true])
        #expect(add.folderRows.map(\.accessibilityValue) == ["Disabled", "Enabled"])
        add.toggleFolder("Movies")
        #expect(add.addButtonTitle == "Add 2 Folders")
        #expect(add.canSave)
    }

    // Changed: the share picker listed shares in the server's order, and settings listed them by name.
    @Test("The SMB share picker lists the shares by name, as settings does, with each share's comment under it")
    func smbSharePicker() async throws {
        let world = try await AppWorld.launch()
        world.nas.setShareListOutcome(.shares([
            OfferedShare(name: "Media", comment: "Movies & TV"),
            OfferedShare(name: "Photos", comment: ""),
            OfferedShare(name: "Backups", comment: ""),
        ]))
        let add = world.app.makeSMBAddServer()

        #expect(add.primaryTitle == "Connect")
        #expect(!add.isPrimaryEnabled)
        add.host = "nas.local"
        add.submitIfReady()
        #expect(add.primaryTitle == "Cancel")
        try await world.until { add.showShareSelector }

        #expect(add.shareRows.map(\.name) == ["Backups", "Media", "Photos"])
        #expect(add.shareRows.map(\.subtitle) == [nil, "Movies & TV", nil])
        #expect(add.addButtonTitle == "Add Shares")
        add.toggleShare("Media")
        #expect(add.addButtonTitle == "Add 1 Share")
        #expect(add.canSave)
    }

    @Test("Cancel, or leaving the SMB form, stops a connect the NAS hasn't answered, and back on the form Connect lists the shares",
          arguments: ConnectStop.allCases)
    func smbConnectStopped(by stop: ConnectStop) async throws {
        let world = try await AppWorld.launch()
        world.nas.setShareListOutcome(.shares([OfferedShare(name: "Media", comment: "")]))
        let add = world.app.makeSMBAddServer()
        await world.nas.connectGate.close()
        add.host = "nas.local"
        add.primaryAction()
        await world.nas.connectGate.awaitArrivals()

        switch stop {
        case .cancel: add.primaryAction()
        case .leavingTheForm: add.cancelConnect()
        }

        #expect(!add.isConnecting)
        #expect(add.primaryTitle == "Connect")
        #expect(add.connectionError == nil)
        await world.nas.connectGate.open()
        add.primaryAction()
        try await world.until { add.showShareSelector }
        #expect(add.shareRows.map(\.name) == ["Media"])
    }

    @Test("Cancel, or leaving the WebDAV form, stops a connect the server hasn't answered, and back on the form Connect lists the folders",
          arguments: ConnectStop.allCases)
    func webDAVConnectStopped(by stop: ConnectStop) async throws {
        let dav = FakeWebDAVServer()
        dav.addFolder("Movies")
        let world = try await AppWorld.launch()
        let add = world.app.makeWebDAVAddServer()
        add.address = dav.address.absoluteString
        add.username = "viewer"
        add.password = "viewer-pass"
        dav.holdResponses()
        add.primaryAction()
        try await world.until { dav.heldResponseCount > 0 }

        switch stop {
        case .cancel: add.primaryAction()
        case .leavingTheForm: add.cancelConnect()
        }

        #expect(!add.isConnecting)
        #expect(add.primaryTitle == "Connect")
        #expect(add.connectionError == nil)
        dav.releaseResponses()
        add.primaryAction()
        try await world.until { add.showFolderSelector }
        #expect(add.folderRows.map(\.name) == ["Movies"])
    }

    @Test("Shares the device can't save say so on the picker and leave Add on; a second try saves them, and Add stays working and off as the picker closes")
    func smbSaveFails() async throws {
        let world = try await AppWorld.launch()
        world.nas.setShareListOutcome(.shares([OfferedShare(name: "Media", comment: "")]))
        let add = world.app.makeSMBAddServer()
        add.host = "nas.local"
        add.connect()
        try await world.until { add.showShareSelector }
        add.toggleShare("Media")
        world.keychainRefusesSaves()

        #expect(await !add.save())
        #expect(add.saveError == "Couldn't save the shares. Try again.")
        #expect(!add.isSaving)
        #expect(add.canSave)
        #expect(await world.smbLibraries() == [])
        #expect(world.app.router.destination == .login)

        world.keychainAcceptsSaves()
        #expect(await add.save())
        #expect(add.saveError == nil)
        #expect(add.isSaving)
        #expect(!add.canSave)
        #expect(await world.smbLibraries() == ["nas.local/Media"])
    }

    @Test("Folders the device can't save say so on the picker and leave Add on; a second try saves them, and Add stays working and off as the picker closes")
    func webDAVSaveFails() async throws {
        let dav = FakeWebDAVServer()
        dav.addFolder("Movies")
        let world = try await AppWorld.launch()
        let add = world.app.makeWebDAVAddServer()
        add.address = dav.address.absoluteString
        add.username = "viewer"
        add.password = "viewer-pass"
        add.connect()
        try await world.until { add.showFolderSelector }
        add.toggleFolder("Movies")
        world.keychainRefusesSaves()

        #expect(await !add.save())
        #expect(add.saveError == "Couldn't save the folders. Try again.")
        #expect(!add.isSaving)
        #expect(add.canSave)
        #expect(await world.app.services.serverStore.servers.isEmpty)
        #expect(world.app.router.destination == .login)

        world.keychainAcceptsSaves()
        #expect(await add.save())
        #expect(add.saveError == nil)
        #expect(add.isSaving)
        #expect(!add.canSave)
        let host = try #require(dav.address.host())
        try await world.until { world.webDAVLibraries == ["\(host)/Movies"] }
    }

    @Test("Picking a NAS Bonjour found fills the host it is reached at")
    func pickingADiscoveredNAS() async throws {
        let world = try await AppWorld.launch()
        let add = world.app.makeSMBAddServer()
        world.advertiseSMB(["Attic"])
        world.mount { await add.discoverServers() }
        try await world.until { add.discoveredServers.map(\.name) == ["Attic"] }

        add.pick(add.discoveredServers[0])

        #expect(add.host == "Attic.local")
    }

    // Changed: a pasted `smb://` address was saved as the host, so the server's address read
    // `smb://smb://nas.local`.
    @Test("An SMB address pasted with its smb:// scheme connects to the host and saves the host alone")
    func pastedSMBAddress() async throws {
        let world = try await AppWorld.launch()
        world.nas.setShareListOutcome(.shares([OfferedShare(name: "Media", comment: "")]))
        let add = world.app.makeSMBAddServer()

        add.host = " smb://nas.local/ "
        add.connect()
        try await world.until { add.showShareSelector }
        add.toggleShare("Media")
        #expect(await add.save())

        #expect(await world.smbLibraries() == ["nas.local/Media"])
    }

    // Changed: the footer said a blank password connects as a guest when an account was saved, and
    // a blank password is sent as that account's.
    @Test("The password form shows the server's address and account, and offers a guest sign-in only to a guest server")
    func passwordRecoveryCopy() async throws {
        let guest = SMBServerData(host: "attic.local", username: "", domain: "WORKGROUP", shares: ["Media"])
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2"), (guest, "")])

        let named = world.app.makePasswordRecovery(id: AppWorld.smbRef.id, data: AppWorld.smbRef.data) {}
        #expect(named.data.systemImage == "externaldrive.badge.wifi")
        #expect(named.addressText == "smb://nas.local")
        #expect(named.accountText == "ana")
        #expect(named.passwordFooter == nil)
        #expect(named.primaryTitle == "Save Password")

        let open = world.app.makePasswordRecovery(id: makeSMBRef(guest).id, data: .smb(guest)) {}
        #expect(open.accountText == "Guest")
        #expect(open.passwordFooter == "Leave blank to connect as a guest.")
    }

    @Test("The WebDAV password form shows the globe Add Server shows WebDAV with")
    func webDAVPasswordRecoveryGlyph() async throws {
        let dav = WebDAVServerData(address: URL(string: "https://dav.example/films/")!, username: "ana", folders: ["Noir"])
        let world = try await AppWorld.launch(savedWebDAV: [(dav, "pw")])
        let ref = AppWorld.webDAVRef(dav)

        let recovery = world.app.makePasswordRecovery(id: ref.id, data: ref.data) {}

        #expect(FileServerData.webDAVSystemImage == "globe")
        #expect(recovery.data.systemImage == FileServerData.webDAVSystemImage)
    }

    @Test("Leaving the password form mid-check stops the check, and back on the form the right password reconnects")
    func passwordRecoveryLeftMidCheck() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.acceptOnly(password: "hunter3")
        await world.nas.connectGate.close()
        var recovered = false
        let recovery = world.app.makePasswordRecovery(id: AppWorld.smbRef.id, data: AppWorld.smbRef.data) { recovered = true }
        recovery.password = "hunter3"
        recovery.primaryAction()
        await world.nas.connectGate.awaitArrivals()

        recovery.cancel()

        #expect(!recovery.isVerifying)
        #expect(recovery.primaryTitle == "Save Password")
        await world.nas.connectGate.open()
        recovery.primaryAction()
        #expect(recovery.isVerifying)
        try await world.until { !recovery.isVerifying }
        #expect(recovered)
        #expect(recovery.errorMessage == nil)
    }

    @Test("The password form's one button turns into Cancel while it checks, and Cancel stops the check")
    func passwordRecoveryCancels() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        await world.nas.connectGate.close()
        var recovered = false
        let recovery = world.app.makePasswordRecovery(id: AppWorld.smbRef.id, data: AppWorld.smbRef.data) { recovered = true }

        recovery.password = "hunter3"
        recovery.primaryAction()
        #expect(recovery.primaryTitle == "Cancel")
        await world.nas.connectGate.awaitArrivals()
        recovery.primaryAction()

        #expect(recovery.primaryTitle == "Save Password")
        #expect(!recovery.isVerifying)
        try await world.until { () async in world.nas.signInsWaiting == 0 }
        await world.nas.connectGate.open()
        #expect(!recovered)
        #expect(world.nas.signIns == 0)
    }

    @Test("A WebDAV server that never answers ends the connect after 10 seconds, saying it timed out")
    func webDAVSilentServerTimesOut() async throws {
        let dav = FakeWebDAVServer()
        let world = try await AppWorld.launch()
        let add = world.app.makeWebDAVAddServer()
        add.address = dav.address.absoluteString
        dav.holdResponses()
        add.primaryAction()
        try await world.until { dav.heldResponseCount > 0 }

        try await world.clock.waitForSleep(dueIn: .seconds(10))
        world.clock.advance(by: .seconds(10))
        try await world.until { !add.isConnecting }

        #expect(add.connectionError == "Timed out. Check the address and try again.")
        #expect(!add.showFolderSelector)
        dav.releaseResponses()
    }

    @Test("A password check the server never answers ends after 10 seconds, saying the server may be off")
    func passwordRecoverySilentServerTimesOut() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        await world.nas.connectGate.close()
        var recovered = false
        let recovery = world.app.makePasswordRecovery(id: AppWorld.smbRef.id, data: AppWorld.smbRef.data) { recovered = true }
        recovery.password = "hunter3"
        recovery.primaryAction()
        await world.nas.connectGate.awaitArrivals()

        try await world.clock.waitForSleep(dueIn: .seconds(10))
        world.clock.advance(by: .seconds(10))
        try await world.until { !recovery.isVerifying }

        #expect(recovery.errorMessage == "Timed out. Check that nas.local is on and try again.")
        #expect(!recovered)
        await world.nas.connectGate.open()
    }
}
