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

    @Test("a folder's sort is remembered until the app quits", .disabled("Pending"))
    func folderRemembersItsSort() async throws {}
}
