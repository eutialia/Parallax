import ParallaxFeatures
import ParallaxFileBrowse
import Testing

/// The titled groups a browsed folder lists: its folders above its videos, each only when it has
/// any.
@MainActor
@Suite("File browse groups", .timeLimit(.minutes(1)))
struct FileBrowseGroupScenarios {
    @Test("a folder holding folders and films lists Folders, then Videos")
    func foldersThenVideos() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([
            FileEntry(name: "Extras", isDirectory: true, size: 0, modifiedAt: nil),
            FileEntry(name: "Heat.mp4", isDirectory: false, size: 1, modifiedAt: nil),
        ], share: "Media")

        let level = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { !level.isLoading }

        #expect(level.folderGroup?.title == "Folders")
        #expect(level.folderGroup?.rows.map(\.name) == ["Extras"])
        #expect(level.videoGroup?.title == "Videos")
        #expect(level.videoGroup?.rows.map(\.displayTitle) == ["Heat"])
    }

    @Test("a folder holding only films lists no Folders group")
    func onlyFilms() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([FileEntry(name: "Heat.mp4", isDirectory: false, size: 1, modifiedAt: nil)], share: "Media")

        let level = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { !level.isLoading }

        #expect(level.folderGroup == nil)
        #expect(level.videoGroup?.rows.map(\.displayTitle) == ["Heat"])
    }
}
