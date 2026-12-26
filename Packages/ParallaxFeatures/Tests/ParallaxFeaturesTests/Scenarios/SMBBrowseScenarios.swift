import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import Testing

@MainActor
@Suite("SMB browse", .timeLimit(.minutes(1)))
struct SMBBrowseScenarios {
    private static func file(_ name: String, modified: TimeInterval = 0, created: TimeInterval = 0) -> FileEntry {
        FileEntry(
            name: name, isDirectory: false, size: 1, modifiedAt: Date(timeIntervalSince1970: modified),
            createdAt: Date(timeIntervalSince1970: created))
    }

    private static func folder(_ name: String) -> FileEntry {
        FileEntry(name: name, isDirectory: true, size: 0, modifiedAt: nil)
    }

    @Test("browsing a share lists folders above films in the chosen order, and a folder tapped at the root or deeper opens what's inside it")
    func browsingListsFoldersAndFilesInOrder() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([
            Self.folder("Shows"), Self.file("Heat.mkv", modified: 300, created: 10), Self.folder("Movies"),
            Self.file("Alien.mp4", modified: 100, created: 30), Self.file("notes.txt"),
            Self.file("Brazil.avi", modified: 200, created: 20),
        ], share: "Media")
        world.nas.setFolder([Self.file("Ran.mkv"), Self.file("Ikiru.mkv")], share: "Media", path: "Movies")
        world.nas.setFolder([Self.folder("Severance")], share: "Media", path: "Shows")
        world.nas.setFolder([Self.file("Severance S1E1.mkv")], share: "Media", path: "Shows/Severance")

        let root = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { !root.isLoading }
        #expect(root.folders.map(\.name) == ["Movies", "Shows"])
        #expect(root.media.map(\.displayTitle) == ["Alien", "Brazil", "Heat"])

        #expect(!BrowseSortMenu.placeholder.isEnabled)
        #expect(root.sortMenu.isEnabled)
        #expect(root.sortMenu.fields.map(\.title) == ["Name", "Date Modified", "Date Created"])
        #expect(root.sortMenu.directions.map(\.title) == ["Newest", "Oldest"])
        #expect(root.sortMenu.fieldTitle == "Date Created")

        root.sortField = .dateModified
        try await world.until { root.media.map(\.displayTitle) == ["Heat", "Brazil", "Alien"] }
        #expect(root.sortMenu.directions.map(\.title) == ["Newest", "Oldest"])
        #expect(root.sortMenu.directions.map(\.systemImage) == ["clock", "clock.arrow.circlepath"])
        #expect(root.sortMenu.direction == .descending)
        #expect(root.sortMenu.fieldTitle == "Date Modified")
        root.sortField = .name
        try await world.until { root.media.map(\.displayTitle) == ["Alien", "Brazil", "Heat"] }
        #expect(root.sortMenu.directions.map(\.title) == ["A to Z", "Z to A"])
        #expect(root.sortMenu.directions.map(\.systemImage) == ["a.square", "z.square"])
        #expect(root.sortMenu.direction == .ascending)
        #expect(root.folders.map(\.name) == ["Movies", "Shows"])

        let movies = await world.openFileFolder(root.path.child(named: "Movies"))
        try await world.until { !movies.isLoading }
        #expect(movies.folders.isEmpty)
        #expect(movies.media.map(\.displayTitle) == ["Ikiru", "Ran"])

        let shows = await world.openFileFolder(root.path.child(named: "Shows"))
        try await world.until { !shows.isLoading }
        let severance = await world.openFileFolder(shows.path.child(named: try #require(shows.folders.first).name))
        try await world.until { !severance.isLoading }
        #expect(severance.path == FileBrowsePath(ref: AppWorld.smbRef, share: "Media", path: "Shows/Severance"))
        #expect([root, movies, severance].map(\.path.isShareRoot) == [true, false, false])
        #expect(severance.media.map(\.displayTitle) == ["Severance S1E1"])
    }

    @Test("a server whose saved password is gone shows the terminal credential state, and entering it again brings browsing back")
    func lostPasswordRecoversThroughPasswordEntry() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.acceptOnly(password: "hunter2")
        world.nas.setFolder([Self.folder("Movies")], share: "Media")
        world.loseSMBPassword(of: AppWorld.smbRef)

        let root = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        #expect(root.setup == .credentialLost)
        #expect(!root.isStalled)

        var recovered = false
        let recovery = world.app.makePasswordRecovery(id: root.path.ref.id, data: root.path.ref.data) { recovered = true }
        recovery.password = "hunter3"
        recovery.submit()
        try await world.until { !recovery.isVerifying }
        #expect(recovery.errorMessage == "nas.local rejected that password. Check it and try again.")
        #expect(!recovered)

        recovery.password = "hunter2"
        recovery.submit()
        try await world.until { !recovery.isVerifying }
        #expect(recovered)
        try await world.until { root.folders.map(\.name) == ["Movies"] }
        #expect(root.setup == .open)
    }

    @Test("entering a server's new password brings back every open folder of that server, the ones under the folder on screen too, and leaves another server's alone")
    func newPasswordReopensEveryFolder() async throws {
        let backup = SMBServerData(host: "backup.local", username: "ana", domain: "WORKGROUP", shares: ["Vault"])
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2"), (backup, "hunter2")])
        world.nas.acceptOnly(password: "hunter2")
        world.nas.setFolder([Self.folder("Movies")], share: "Media")
        world.nas.setFolder([Self.folder("Noir")], share: "Media", path: "Movies")
        world.nas.setFolder([Self.folder("2025")], share: "Vault")
        let vault = await world.openFileFolder(makeSMBRef(backup), share: "Vault")
        let root = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        let movies = await world.openFileFolder(root.path.child(named: "Movies"))
        try await world.until { root.folders.count == 1 && movies.folders.count == 1 && vault.listing == .listed }

        world.nas.acceptOnly(password: "hunter3")
        await world.app.services.flushSMBConnections()
        [root, movies].forEach { $0.load() }
        try await world.until { [root, movies].allSatisfy { if case .failed = $0.listing { true } else { false } } }

        let recovery = world.app.makePasswordRecovery(id: AppWorld.smbRef.id, data: AppWorld.smbRef.data) {}
        recovery.password = "hunter3"
        recovery.submit()

        try await world.until { [root, movies].allSatisfy { $0.listing == .listed } }
        #expect(root.folders.map(\.name) == ["Movies"] && movies.folders.map(\.name) == ["Noir"])
        #expect(vault.listing == .listed)
    }

    @Test("a folder whose first appearance was cancelled before it opened lists on the next appearance")
    func cancelledFirstAppearanceOpensOnTheNext() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([Self.folder("Movies")], share: "Media")
        let level = world.app.makeFileBrowse(FileBrowsePath(ref: AppWorld.smbRef, share: "Media", path: ""))

        let firstAppearance = Task { await level.appear() }
        firstAppearance.cancel()
        await firstAppearance.value
        #expect(level.setup == .opening)
        #expect(level.folders.isEmpty)

        let secondAppearance = Task { await level.appear() }
        try await world.until { level.folders.map(\.name) == ["Movies"] }
        secondAppearance.cancel()
        #expect(level.setup == .open)
    }

    @Test("tapping a film asks the player to play it, from a bridged URL that carries no credentials")
    func tappingAFilmPlaysTheResolvedItem() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([Self.file("Heat.mp4"), Self.file("Heat.en.srt")], share: "Media", path: "Movies")
        world.nas.setContents(AppWorld.mp4Bytes)
        let movies = await world.openFileFolder(AppWorld.smbRef, share: "Media", path: "Movies")
        try await world.until { !movies.isLoading }

        movies.play(try #require(movies.media.first))

        guard case .file(let item, let ref, _) = world.app.playback.request?.target else {
            Issue.record("the presenter holds no SMB play request: \(String(describing: world.app.playback.request?.target))")
            return
        }
        #expect(item.displayTitle == "Heat")
        #expect(ref == AppWorld.smbRef)
        try await world.openPlayer()
        let url = try #require(world.engine.loadedAssets.last?.url)
        #expect(url.scheme == "http")
        #expect(url.lastPathComponent == "Heat.mp4")
        #expect(!url.absoluteString.contains("hunter2"))
    }
}
