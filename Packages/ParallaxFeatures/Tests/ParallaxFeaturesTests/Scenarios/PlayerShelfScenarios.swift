import Testing

/// The shelf under the player's bar: its tabs, the episode, video and chapter cards they open,
/// and the season row.
@MainActor
@Suite("Player shelf", .timeLimit(.minutes(1)))
struct PlayerShelfScenarios {
    // MARK: Tabs

    @Test("while a Jellyfin episode plays, an Episodes tab opens the shelf with its season's episodes in order and the playing one selected",
          .disabled("Pending"))
    func episodesTab() async throws {}

    @Test("while a Jellyfin movie plays, there is no Episodes tab", .disabled("Pending"))
    func movieHasNoEpisodesTab() async throws {}

    @Test("while a share film plays, a Videos tab lists the folder's videos in the grid's sort with the playing film selected, and nothing that isn't a video",
          .disabled("Pending"))
    func videosTab() async throws {}

    @Test("while the only video in a share folder plays, there is no Videos tab", .disabled("Pending"))
    func singleVideoHasNoVideosTab() async throws {}

    @Test("a video with no chapters has no Chapters tab, and with neither list there are no tabs", .disabled("Pending"))
    func noTabsWithoutContent() async throws {}

    @Test("each episode or video card shows the item's picture, title, length and progress as its tile does elsewhere",
          .disabled("Pending"))
    func cardsReadAsTiles() async throws {}

    @Test("on iPhone and iPad, choosing the open tab closes the shelf, and choosing the other tab shows its shelf in place",
          .disabled("Pending"))
    func tabsToggle() async throws {}

    // MARK: While the shelf is open

    @Test("while a shelf is open, every other control dims and takes no input", .disabled("Pending"))
    func openShelfLeavesTheRestInert() async throws {}

    @Test("an open shelf keeps the controls up past the hide time", .disabled("Pending"))
    func openShelfHoldsTheControls() async throws {}

    @Test("on iPhone and iPad, a tap outside the open shelf closes it and does nothing else, and a second tap there is no double-tap seek",
          .disabled("Pending"))
    func tapOutsideClosesTheShelf() async throws {}

    @Test("on iPhone and iPad, a swipe down with the shelf open closes the shelf, not the player", .disabled("Pending"))
    func swipeDownClosesTheShelf() async throws {}

    // MARK: Chapters

    @Test("a video with chapters shows a Chapters tab listing them in order with the one under the playhead selected, and choosing one seeks to its start",
          .disabled("Pending"))
    func chaptersTab() async throws {}

    @Test("a Jellyfin chapter's picture is its chapter image, else the trickplay frame at its start", .disabled("Pending"))
    func jellyfinChapterPictures() async throws {}

    @Test("a share film's chapter picture is the frame at the chapter's start", .disabled("Pending"))
    func shareChapterPictures() async throws {}

    @Test("when no chapter has a picture, the shelf shows title cards with each chapter's start and name", .disabled("Pending"))
    func chapterTitleCards() async throws {}

    // MARK: Seasons

    @Test("a series with more than one season shows a season row with the playing episode's season selected, and choosing another shows its episodes without changing what plays",
          .disabled("Pending"))
    func seasonRow() async throws {}

    @Test("a series with one season shows no season row", .disabled("Pending"))
    func singleSeasonHasNoRow() async throws {}

    @Test("a season whose episodes fail to load shows the failure in place of the cards, and choosing it again retries",
          .disabled("Pending"))
    func seasonFailureRetries() async throws {}
}
