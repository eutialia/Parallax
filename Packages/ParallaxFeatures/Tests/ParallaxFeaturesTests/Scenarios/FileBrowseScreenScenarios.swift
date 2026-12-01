import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import Testing

/// What a browse level shows in place of its wall, and the words it shows there.
@MainActor
@Suite("A browse level's screen", .timeLimit(.minutes(1)))
struct FileBrowseScreenScenarios {
    @Test("a level waits on the wall's placeholder until it opens, then shows the wall under its folder's name")
    func loadingThenTheWall() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([Self.folder("S1")], share: "Media", path: "Shows/Severance")
        let level = world.app.makeFileBrowse(FileBrowsePath(ref: AppWorld.smbRef, share: "Media", path: "Shows/Severance"))
        #expect(level.screen == .loading)

        world.mount { await level.appear() }

        try await world.until { level.screen == .wall }
        #expect(level.title == "Severance")
    }

    @Test("a share's root is titled by the share")
    func rootIsTitledByTheShare() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])

        let root = world.app.makeFileBrowse(FileBrowsePath(ref: AppWorld.smbRef, share: "Media", path: ""))

        #expect(root.title == "Media")
    }

    @Test("a server whose saved password is gone can't open its share, and offers to enter it again")
    func lostPasswordCantOpen() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.loseSMBPassword(of: AppWorld.smbRef)

        let root = await world.openFileFolder(AppWorld.smbRef, share: "Media")

        guard case .cantOpen(let notice) = root.screen else {
            Issue.record("the share opened: \(root.screen)")
            return
        }
        #expect(notice.title == "Can't Open Share")
        #expect(notice.message == "The saved password couldn't be read. Enter it again in this server's settings to reconnect.")
        #expect(notice.passwordRecovery == "Enter Password…")
    }

    @Test("a sign-in the server refuses, folders deep, says so and offers to enter the password again")
    func signInRefusedAtDepth() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setListingOutcome(.fails(FileShareError.signInRefused))

        let level = await world.openFileFolder(AppWorld.smbRef, share: "Media", path: "Shows/Severance")

        try await world.until { !level.isLoading }
        #expect(level.screen == .signInRefused(FileBrowseNotice(
            title: "Sign-In Refused",
            message: "nas.local rejected the sign-in. Enter the password again to reconnect.",
            passwordRecovery: "Enter Password…"
        )))
    }

    @Test("a share root that won't list is called unavailable, and points at Settings instead of a password")
    func shareUnavailable() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setListingOutcome(.fails(FileShareError.notFound))

        let root = await world.openFileFolder(AppWorld.smbRef, share: "Media")

        try await world.until { !root.isLoading }
        guard case .shareUnavailable(let notice) = root.screen else {
            Issue.record("the share listed: \(root.screen)")
            return
        }
        #expect(notice.title == "Share Unavailable")
        #expect(notice.message == "The Media share isn’t available on nas.local. It may be offline, renamed, or no longer shared. If it’s gone for good, remove it from this server in Settings.")
        #expect(notice.passwordRecovery == nil)
    }

    @Test("a folder that won't list, or a root whose failure explains itself, says it couldn't open and why",
          arguments: [
              ("Movies", FileShareError.notFound, "Couldn't open Movies", "Couldn't find that item."),
              ("", .cannotSeek, "Couldn't open Media", "This server can't send part of a file, so its videos can't play."),
          ])
    func folderFailed(path: String, failure: FileShareError, title: String, message: String) async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setListingOutcome(.fails(failure))

        let level = await world.openFileFolder(AppWorld.smbRef, share: "Media", path: path)

        try await world.until { !level.isLoading }
        #expect(level.screen == .folderFailed(FileBrowseNotice(title: title, message: message)))
    }

    @Test("a folder with nothing to browse or play says Nothing Here")
    func emptyFolder() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([FileEntry(name: "notes.txt", isDirectory: false, size: 1, modifiedAt: nil)], share: "Media")

        let root = await world.openFileFolder(AppWorld.smbRef, share: "Media")

        try await world.until { !root.isLoading }
        #expect(root.screen == .empty(FileBrowseNotice(
            title: "Nothing Here", message: "This folder has no subfolders or playable media."
        )))
    }

    private static func folder(_ name: String) -> FileEntry {
        FileEntry(name: name, isDirectory: true, size: 0, modifiedAt: nil)
    }
}
