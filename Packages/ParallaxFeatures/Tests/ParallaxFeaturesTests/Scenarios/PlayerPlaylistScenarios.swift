import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import Testing

/// Moving between the videos around the one playing, and the share folder's list over time.
@MainActor
@Suite("Player playlist", .timeLimit(.minutes(1)))
struct PlayerPlaylistScenarios {
    // MARK: Switching

    @Test("choosing a card plays that item in the same player, and the one before it saves its position as closing would",
          .disabled("Pending"))
    func cardSwitches() async throws {}

    @Test("next and previous play the neighbouring video in a share folder, previous disabled on the first and next on the last",
          .disabled("Pending"))
    func shareNeighbours() async throws {}

    @Test("next on a season's last episode plays the next season's first, and previous on a first episode plays the previous season's last",
          .disabled("Pending"))
    func crossSeasonNeighbours() async throws {}

    @Test("after a switch the title, chapters, audio and subtitles are the new item's, and closing refreshes both items' tiles",
          .disabled("Pending"))
    func switchCarriesTheNewItem() async throws {}

    @Test("a switch chosen while another is still loading replaces it, and only the last one plays", .disabled("Pending"))
    func laterSwitchWins() async throws {}

    @Test("a share film that plays to its end starts the next video in the folder, and the last one closes the player",
          .disabled("Pending"))
    func shareFilmRollsOn() async throws {}

    // MARK: The share list over time

    @Test("the list keeps the sort the grid had when the film started while the player is open", .disabled("Pending"))
    func listKeepsItsSort() async throws {}

    @Test("a file added while the player is open appears in its sorted place when the Videos shelf next opens, a removed one leaves, and the playing film stays",
          .disabled("Pending"))
    func listFollowsTheFolder() async throws {}

    @Test("a folder's sort is remembered until the app quits")
    func folderRemembersItsSort() async throws {
        let (world, folder) = try await Self.folder(of: ["Beta.mp4", "Alpha.mp4", "Gamma.mp4"])
        #expect(folder.media.map(\.displayTitle) == ["Gamma", "Alpha", "Beta"])

        folder.sortField = .name
        try await world.until { folder.media.map(\.displayTitle) == ["Alpha", "Beta", "Gamma"] }
        let reopened = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { reopened.media.count == 3 }
        #expect(reopened.sort == BrowseSort(field: .name, direction: .ascending))
        #expect(reopened.media.map(\.displayTitle) == ["Alpha", "Beta", "Gamma"])

        await world.relaunch()
        let afterQuit = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { afterQuit.media.count == 3 }
        #expect(afterQuit.sort == .default)
        #expect(afterQuit.media.map(\.displayTitle) == ["Gamma", "Alpha", "Beta"])
    }

    // MARK: - Helpers

    /// A share folder of twelve-second films, created a day apart in the order given, launched
    /// and open on screen in its default order, newest first.
    static func folder(of names: [String]) async throws -> (AppWorld, FileBrowseViewModel) {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        let film = try Self.film()
        world.nas.setFolder(names.enumerated().map { day, name in
            FileEntry(name: name, isDirectory: false, size: Int64(film.count), modifiedAt: nil,
                      createdAt: Date(timeIntervalSince1970: Double(day) * 86_400))
        }, share: "Media")
        names.forEach { world.nas.setContents(film, atPath: $0) }
        let folder = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { folder.media.count == names.count }
        return (world, folder)
    }

    private static func film() throws -> Data {
        try Data(contentsOf: try #require(Bundle.module.url(forResource: "Fixtures/numbered-h264", withExtension: "mp4")))
    }
}
