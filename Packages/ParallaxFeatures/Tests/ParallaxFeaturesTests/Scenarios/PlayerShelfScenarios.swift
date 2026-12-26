import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import Testing

/// The shelf under the player's bar: its tabs, the episode, video and chapter cards they open,
/// and the season row.
@MainActor
@Suite("Player shelf", .timeLimit(.minutes(1)))
struct PlayerShelfScenarios {
    private static let hideDelay = Duration.seconds(3)
    private static let surface = CGSize(width: 900, height: 400)
    private static let rightThird = CGPoint(x: 800, y: 200)

    // MARK: Tabs

    @Test("while a Jellyfin episode plays, an Episodes tab opens the shelf with its season's episodes in order and the playing one selected")
    func episodesTab() async throws {

        let (world, den, player, controls) = try await playSeverance(episodes: [3], playing: "Severance S1E2")
        #expect(controls.shelfTabs == [.episodes])

        controls.choose(.episodes)
        #expect(controls.interaction.shelf == .episodes)
        let episodes = try await loadedEpisodes(player, world)
        #expect(episodes.map { player.tile(for: $0).title } == ["1. Severance S1E1", "2. Severance S1E2", "3. Severance S1E3"])
        #expect(player.playingEntryID == ItemID(rawValue: den.itemID(of: "Severance S1E2")))
        #expect(world.app.playback.request?.session?.id == ServerID(rawValue: den.id))

        controls.play(.episode(episodes[2]))
        #expect(controls.interaction.shelf == nil)
        try await world.until { player.title == "3. Severance S1E3" && world.engines.count == 2 }
        #expect(player.playingEntryID == episodes[2].id)
        try await world.closesPlayer()
    }

    @Test("while a Jellyfin movie plays, there is no Episodes tab")
    func movieHasNoEpisodesTab() async throws {

        let (world, _, controls) = try await playHeat()
        #expect(controls.shelfTabs == [.chapters])
        try await world.closesPlayer()
    }

    @Test("while a video loads there is no Chapters tab, and it appears once the video plays")
    func chaptersTabWaitsForPlayback() async throws {

        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .chapters(of: "Heat", [("Opening", 0), ("Heist", 3600)])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        let controls = world.touchControls(for: player)
        try await world.until { !player.chapters.isEmpty }
        #expect(controls.shelfTabs.isEmpty)

        try await world.streamPlays(at: .seconds(10), of: .seconds(10200))
        #expect(controls.shelfTabs == [.chapters])
        try await world.closesPlayer()
    }

    @Test("an open Chapters shelf closes when the next episode starts to load")
    func chaptersShelfClosesWithItsTab() async throws {

        let (world, _, player, controls) = try await playSeverance(
            episodes: [2], playing: "Severance S1E1", chapters: [("Cold Open", 0), ("Lumon", 600)])
        controls.choose(.chapters)
        #expect(controls.interaction.shelf == .chapters)

        controls.playNext()
        try await world.until { player.title == "2. Severance S1E2" }
        try await world.until { controls.interaction.shelf == nil }
        #expect(!controls.shelfTabs.contains(.chapters))
        try await world.closesPlayer()
    }

    @Test("on the remote, an open Chapters shelf closes when the next episode starts to load")
    func remoteChaptersShelfClosesWithItsTab() async throws {

        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .chapters(of: "Severance S1E1", [("Cold Open", 0), ("Lumon", 600)])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        let controls = world.remoteControls(for: player)
        try await world.streamPlays(at: .seconds(10), of: .seconds(3000))
        try await world.until { controls.state == .floor }
        controls.send(.click(.up))
        controls.choose(.chapters)
        #expect(controls.shelfOwnsScreen)

        controls.playNext()
        try await world.until { player.title == "2. Severance S1E2" }
        try await world.until { !controls.shelfOwnsScreen }
        try await world.closesPlayer()
    }

    @Test("while a share film plays, a Videos tab lists the folder's videos in the grid's sort with the playing film selected, and nothing that isn't a video")
    func videosTab() async throws {

        let (world, folder) = try await folderWithNotes(["Gamma.mp4", "Alpha.mp4", "Beta.mp4"])
        folder.sortField = .name
        try await world.until { folder.media.map(\.displayTitle) == ["Alpha", "Beta", "Gamma"] }
        folder.play(folder.media[1])
        let player = try await world.openPlayer()
        let controls = world.touchControls(for: player)
        #expect(controls.shelfTabs == [.videos])

        controls.choose(.videos)
        #expect(controls.interaction.shelf == .videos)
        #expect(player.shelfVideos.map(\.displayTitle) == ["Alpha", "Beta", "Gamma"])
        #expect(player.playingEntryID == folder.media[1].id)
        #expect(world.app.playback.request?.session == nil)
        try await world.closesPlayer()
    }

    @Test("while the only video in a share folder plays, there is no Videos tab")
    func singleVideoHasNoVideosTab() async throws {

        let (world, folder) = try await folderWithNotes(["Alpha.mp4"])
        folder.play(folder.media[0])
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(12))
        #expect(player.shelfTabs.isEmpty)
        try await world.closesPlayer()
    }

    @Test("a video with no chapters has no Chapters tab, and with neither list there are no tabs")
    func noTabsWithoutContent() async throws {

        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10), of: .seconds(10200))
        #expect(player.shelfTabs.isEmpty)
        #expect(player.chapterCards.isEmpty)
        try await world.closesPlayer()
    }

    @Test("each episode or video card shows the item's picture, title, length and progress as its tile does elsewhere, and the card of the one playing opens its line with Playing")
    func cardsReadAsTiles() async throws {
        let (world, den, player, controls) = try await playSeverance(episodes: [3], playing: "Severance S1E1",
                                                                      watched: ("Severance S1E2", minutes: 10))
        controls.choose(.episodes)
        let episodes = try await loadedEpisodes(player, world)
        let detail = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: try await world.session(on: den))
        await detail.appeared()
        let tiles = episodes.map(player.tile(for:))
        let elsewhere = episodes.map(detail.tile(for:))
        #expect(tiles.dropFirst() == elsewhere.dropFirst())
        #expect(tiles[0].title == elsewhere[0].title)
        #expect(tiles[0].text.line?.leading == "Playing · " + (try #require(elsewhere[0].caption)))
        #expect(tiles[0].text.footer == elsewhere[0].text.footer)
        #expect(tiles[0].badge == elsewhere[0].badge)
        #expect(tiles[1].progress != nil)
        #expect(tiles[1].caption != nil)
        try await world.closesPlayer()

        let (share, folder) = try await PlayerPlaylistScenarios.folderByName(["Alpha.mp4", "Beta.mp4"])
        let (alpha, beta) = (folder.media[0], folder.media[1])
        // The grid showed it: thumbnails are made while nothing plays.
        _ = await folder.tile(for: alpha)
        _ = await folder.tile(for: beta)
        folder.play(alpha)
        let film = try await share.openPlayer()
        let filmControls = share.touchControls(for: film)
        try await share.streamPlays(at: .seconds(8.5), of: .seconds(12))
        filmControls.play(.video(beta))
        try await PlayerPlaylistScenarios.plays("Beta", film, share, engine: 2)

        filmControls.choose(.videos)
        let card = await film.tile(for: alpha)
        #expect(card == (await folder.tile(for: alpha)))
        #expect(card.text.footer?.progress == 8.5 / 12)
        #expect(film.listedTile(for: beta).text.line?.leading?.hasPrefix("Playing") == true)
        #expect(film.listedTile(for: alpha) == FileTile(listed: alpha))
        let playing = await film.tile(for: beta)
        let grid = await folder.tile(for: beta)
        #expect(playing.text.line?.leading == "Playing" + (grid.text.line?.leading.map { " · " + $0 } ?? ""))
        #expect(playing.text.line?.trailing == grid.text.line?.trailing)
        #expect(playing.text.title == grid.text.title)
        #expect(playing.artwork == grid.artwork)
        try await share.closesPlayer()
    }

    @Test("on iPhone and iPad, choosing the open tab closes the shelf, and choosing the other tab shows its shelf in place")
    func tabsToggle() async throws {

        let (world, _, _, controls) = try await playSeverance(episodes: [2], playing: "Severance S1E1",
                                                              chapters: [("Cold open", 0), ("Titles", 60)])
        #expect(controls.shelfTabs.map(\.title) == ["Episodes", "Chapters"])

        controls.choose(.episodes)
        #expect(controls.interaction.shelf == .episodes)
        controls.choose(.chapters)
        #expect(controls.interaction.shelf == .chapters)
        controls.choose(.chapters)
        #expect(controls.interaction.shelf == nil)
        #expect(controls.visible)
        try await world.closesPlayer()
    }

    @Test("the playing episode's card does nothing when chosen: the shelf stays open and the episode plays on")
    func playingCardDoesNothing() async throws {

        let (world, _, player, controls) = try await playSeverance(episodes: [3], playing: "Severance S1E2")
        controls.choose(.episodes)
        let episodes = try await loadedEpisodes(player, world)

        controls.play(.episode(episodes[1]))
        try await world.engine.settle()
        #expect(controls.interaction.shelf == .episodes)
        #expect(world.engines.count == 1)
        #expect(world.engine.rate == 1)
        try await world.closesPlayer()
    }

    @Test("on Apple TV, the playing episode's card does nothing when chosen")
    func remotePlayingCardDoesNothing() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        let controls = world.remoteControls(for: player)
        try await world.streamPlays(at: .seconds(10), of: .seconds(3000))
        try await world.until { controls.state == .floor }
        controls.send(.click(.up))
        controls.choose(.episodes)
        let episodes = try await loadedEpisodes(player, world)

        controls.play(.episode(episodes[0]))
        try await world.engine.settle()
        #expect(controls.shelfOwnsScreen)
        #expect(world.engines.count == 1)
        try await world.closesPlayer()
    }

    @Test("on Apple TV, an episode card plays that episode and closes the shelf, and a scrubber step still waiting seeks nothing")
    func remoteCardPlays() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        let controls = world.remoteControls(for: player)
        try await world.streamPlays(at: .seconds(10), of: .seconds(3000))
        try await world.until { controls.state == .floor }
        controls.send(.click(.up))
        #expect(controls.shelfTabs == [.episodes])
        controls.scrubberFocusChanged(true)
        controls.step(.right)
        try #require(player.pendingSeekTarget != nil)

        controls.choose(.episodes)
        let episodes = try await loadedEpisodes(player, world)
        controls.play(.episode(episodes[1]))

        #expect(!controls.shelfOwnsScreen)
        #expect(player.pendingSeekTarget == nil)
        try await world.until { player.title == "2. Severance S1E2" && world.engines.count == 2 }
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.engine.settle()
        #expect(!world.engine.calls.contains { $0.hasPrefix("seek(") })
        try await world.closesPlayer()
    }

    // MARK: While the shelf is open

    @Test("while a shelf is open, the top bar, the centre transport and the Skip button give way to it, and the chips and the bar dim and take no input")
    func openShelfLeavesTheRestInert() async throws {

        let (world, _, controls) = try await playHeat()
        controls.open(.speed)
        #expect(!controls.shelfOwnsScreen)
        #expect(controls.showsTransport && controls.segmentPromptEnabled)

        controls.choose(.chapters)
        #expect(controls.shelfOwnsScreen)
        #expect(controls.interaction.panel == nil)
        #expect(!controls.pullToDismissEnabled)
        #expect(!controls.showsTransport && !controls.segmentPromptEnabled)

        controls.choose(.chapters)
        #expect(!controls.shelfOwnsScreen)
        #expect(controls.pullToDismissEnabled)
        #expect(controls.showsTransport && controls.segmentPromptEnabled)
        try await world.closesPlayer()
    }

    @Test("an open shelf keeps the controls up past the hide time")
    func openShelfHoldsTheControls() async throws {

        let (world, _, controls) = try await playHeat()
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        controls.choose(.chapters)
        world.clock.advance(by: Self.hideDelay * 2)
        try await world.until { !world.clock.pendingSleeps.contains(Self.hideDelay) }
        #expect(controls.visible)

        controls.choose(.chapters)
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: Self.hideDelay)
        try await world.until { !controls.visible }
        try await world.closesPlayer()
    }

    @Test("on iPhone and iPad, a tap outside the open shelf closes it and does nothing else, and a second tap there is no double-tap seek")
    func tapOutsideClosesTheShelf() async throws {

        let (world, player, controls) = try await playHeat()
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: Self.hideDelay)
        try await world.until { !controls.visible }

        controls.tap(at: Self.rightThird, in: Self.surface)
        #expect(controls.visible)
        controls.choose(.chapters)
        controls.tap(at: Self.rightThird, in: Self.surface)
        #expect(controls.interaction.shelf == nil)
        #expect(controls.visible)

        controls.tap(at: Self.rightThird, in: Self.surface)
        #expect(controls.shownBurst == nil)
        #expect(player.pendingSeekTarget == nil)
        #expect(!world.engine.calls.contains { $0.hasPrefix("seek(") })
        try await world.closesPlayer()
    }

    @Test("on iPhone and iPad, a swipe down with the shelf open closes the shelf, not the player")
    func swipeDownClosesTheShelf() async throws {

        let (world, _, controls) = try await playHeat()
        controls.choose(.chapters)
        #expect(!controls.pullToDismissEnabled)

        controls.closeShelf()
        #expect(controls.interaction.shelf == nil)
        #expect(controls.visible)
        #expect(world.app.playback.request != nil)
        try await world.closesPlayer()
    }

    // MARK: Chapters

    @Test("a video with chapters shows a Chapters tab listing them in order, each with its place, name and start, the one under the playhead selected with Playing before its start, and choosing one seeks to its start")
    func chaptersTab() async throws {

        let (world, player, controls) = try await playHeat()
        controls.choose(.chapters)
        let cards = player.chapterCards
        #expect(cards.map(\.id) == [0, 1])
        #expect(cards.map(\.text.accessibilityLabel) == ["Opening, Playing · 0:00", "Heist, 1:00:00"])
        #expect(cards.map(\.text.showsTitleUnderArt) == [true, true])
        #expect(cards.map(\.number) == ["1", "2"])
        #expect(cards.map(\.isSelected) == [true, false])

        controls.seek(to: cards[1])
        #expect(controls.interaction.shelf == nil)
        try await world.until { world.engine.calls.contains("seek(3600.0)") }
        try await world.closesPlayer()
    }

    @Test("a Jellyfin chapter's picture is its chapter image, else the trickplay frame at its start")
    func jellyfinChapterPictures() async throws {

        typealias Sheet = ScrubPreviewScenarios
        let tile = try Sheet.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Sheet.red, Sheet.green, Sheet.blue, Sheet.yellow])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .chapters(of: "Heat", [("Opening", 0), ("Heist", 15), ("Escape", 25)])
            .chapterImages(of: "Heat", [nil, "c1", nil])
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 4, intervalMilliseconds: 10_000, tiles: [0: tile]),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(5), of: .seconds(40))

        let cards = player.chapterCards
        let heat = ItemID(rawValue: den.itemID(of: "Heat"))
        #expect(cards.map(\.picture) == [
            .frame, .image(ImageRef(itemID: heat, kind: .chapter(index: 1), tag: ImageTag(rawValue: "c1"))), .frame,
        ])
        let frame = try #require(await player.chapterFrame(for: cards[2], pixelHeight: 90))
        try Sheet.expectColor(frame, closeTo: Sheet.blue)
        try await world.closesPlayer()
    }

    @Test("a share film's chapter picture is the frame at the chapter's start")
    func shareChapterPictures() async throws {

        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(named: "Heat.mkv", contents: try Self.fixture("chaptered", "mkv"))
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .zero, of: .seconds(3))

        let cards = player.chapterCards
        #expect(cards.map(\.picture) == [.frame, .frame, .frame])
        let frame = try #require(await player.chapterFrame(for: cards[2], pixelHeight: 90))
        #expect(frame.width > 0 && frame.height > 0)
        try await world.closesPlayer()
    }

    @Test("concurrent Jellyfin chapter cards on the same trickplay sheet fetch that tile once")
    func concurrentTrickplayChapterCardsCoalesceSheetFetch() async throws {
        typealias Sheet = ScrubPreviewScenarios
        let tile = try Sheet.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Sheet.red, Sheet.green, Sheet.blue, Sheet.yellow])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .chapters(of: "Heat", [("Opening", 0), ("Heist", 15), ("Escape", 25)])
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 4, intervalMilliseconds: 10_000, tiles: [0: tile]),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(5), of: .seconds(40))

        let cards = player.chapterCards
        den.holdResponses(to: .trickplay)
        let first = Task { await player.chapterFrame(for: cards[0], pixelHeight: 90) }
        let second = Task { await player.chapterFrame(for: cards[1], pixelHeight: 90) }
        let third = Task { await player.chapterFrame(for: cards[2], pixelHeight: 90) }
        try await world.until { den.heldResponseCount == 1 }
        await Task.yield()
        #expect(den.heldResponseCount == 1)

        den.releaseResponses()
        let images = await [first.value, second.value, third.value]
        try Sheet.expectColor(try #require(images[0]), closeTo: Sheet.red)
        try Sheet.expectColor(try #require(images[1]), closeTo: Sheet.green)
        try Sheet.expectColor(try #require(images[2]), closeTo: Sheet.blue)
        #expect(den.trickplayRequests.count == 1)
        try await world.closesPlayer()
    }

    @Test("cancelling a share film's chapter frame load does not block loading that chapter afterward")
    func cancelledShareChapterFrameDoesNotPoisonBucket() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(named: "Heat.mkv", contents: try Self.fixture("chaptered", "mkv"))
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .zero, of: .seconds(3))

        let card = try #require(player.chapterCards.last)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await player.chapterFrame(for: card, pixelHeight: 90)
        }
        #expect(await cancelled.value == nil)

        let frame = try #require(await player.chapterFrame(for: card, pixelHeight: 90))
        #expect(frame.width > 0 && frame.height > 0)
        try await world.closesPlayer()
    }

    @Test("when no chapter has a picture, each card shows a plain box")
    func chapterPlainCards() async throws {

        let (world, player, _) = try await playHeat()
        let cards = player.chapterCards
        #expect(cards.map(\.picture) == [nil, nil])
        #expect(await player.chapterFrame(for: cards[0], pixelHeight: 90) == nil)
        try await world.closesPlayer()
    }

    // MARK: Seasons

    @Test("a series with more than one season offers a season menu that reads the playing episode's season; it opens a panel of the seasons over the shelf with the shown one ticked, and picking another closes the panel, shows that season's episodes and names it without changing what plays; the menu shows only beside the open Episodes shelf")
    func seasonMenu() async throws {

        let (world, den, player, controls) = try await playSeverance(
            episodes: [2, 2], playing: "Severance S1E2", chapters: [("Cold Open", 0), ("Lumon", 600)])
        let (first, second) = (Self.season(1, den), Self.season(2, den))
        controls.choose(.episodes)
        try await world.until { controls.seasonMenuTitle != nil }
        #expect(player.seasonShelf?.seasons.map(\.id) == [first, second])
        #expect(player.seasonShelf?.shown == first)
        #expect(controls.seasonMenuTitle == "Season 1")

        controls.open(.seasons)
        #expect(controls.interaction.panel?.kind == .seasons)
        #expect(controls.interaction.shelf == .episodes)
        let seasons = player.menu(.seasons)
        #expect(seasons.rows.map(\.title) == ["Season 1", "Season 2"])
        #expect(seasons.rows.map(\.isSelected) == [true, false])
        controls.pick(seasons.rows[1])
        #expect(controls.interaction.panel == nil)
        #expect(controls.interaction.shelf == .episodes)
        try await world.until { player.seasonShelf?.shown == second }
        #expect(controls.seasonMenuTitle == "Season 2")
        #expect(player.menu(.seasons).rows.map(\.isSelected) == [false, true])
        let episodes = try await loadedEpisodes(player, world) { $0.first?.seasonID == second }
        #expect(episodes.map(\.name) == ["Severance S2E1", "Severance S2E2"])
        #expect(player.title == "2. Severance S1E2")
        #expect(world.engines.count == 1)

        controls.choose(.chapters)
        #expect(controls.seasonMenuTitle == nil)
        controls.choose(.episodes)
        #expect(controls.seasonMenuTitle == "Season 1")
        controls.choose(.episodes)
        #expect(controls.seasonMenuTitle == nil)
        try await world.closesPlayer()
    }

    @Test("on the remote, the season menu reads the shown season while the Episodes shelf is open and opens a panel of the seasons over it; Back closes the panel and leaves the shelf, picking a season closes the panel and shows it; the menu goes with the shelf to another tab or Back")
    func remoteSeasonMenu() async throws {

        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2, 2])
            .chapters(of: "Severance S2E1", [("Cold Open", 0), ("Lumon", 600)])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S2E1", on: den)
        let player = try await world.openPlayer()
        let controls = world.remoteControls(for: player)
        try await world.streamPlays(at: .seconds(10), of: .seconds(3000))
        try await world.until { controls.state == .floor }
        controls.send(.click(.up))
        #expect(controls.seasonMenuTitle == nil)

        controls.choose(.episodes)
        try await world.until { controls.seasonMenuTitle == "Season 2" }
        controls.open(.seasons)
        #expect(controls.interaction.panel?.kind == .seasons)
        controls.back()
        #expect(controls.interaction.panel == nil)
        #expect(controls.interaction.shelf == .episodes)
        controls.open(.seasons)
        let seasons = player.menu(.seasons)
        #expect(seasons.rows.map(\.isSelected) == [false, true])
        controls.pick(seasons.rows[0])
        #expect(controls.interaction.panel == nil)
        #expect(controls.interaction.shelf == .episodes)
        try await world.until { controls.seasonMenuTitle == "Season 1" }
        #expect(player.title == "1. Severance S2E1")

        controls.choose(.chapters)
        #expect(controls.seasonMenuTitle == nil)
        controls.choose(.episodes)
        #expect(controls.seasonMenuTitle == "Season 2")
        controls.back()
        #expect(controls.seasonMenuTitle == nil)
        try await world.closesPlayer()
    }

    @Test("a series with one season offers no season menu")
    func singleSeasonHasNoMenu() async throws {

        let (world, _, player, controls) = try await playSeverance(episodes: [3], playing: "Severance S1E1")
        controls.choose(.episodes)
        try await world.until { player.seasonShelf?.seasons.count == 1 }
        #expect(controls.seasonMenuTitle == nil)
        try await world.closesPlayer()
    }

    @Test("a season whose episodes fail to load shows the failure in place of the cards, and choosing it again retries")
    func seasonFailureRetries() async throws {

        let (world, den, player, controls) = try await playSeverance(episodes: [2, 2], playing: "Severance S1E1")
        let second = Self.season(2, den)
        controls.choose(.episodes)
        _ = try await loadedEpisodes(player, world)

        den.holdResponses(to: .episodes)
        player.showSeason(second)
        #expect(player.seasonShelf?.episodes == .loading)
        try await world.until { den.heldResponseCount == 1 }
        den.timeOutHeldResponses()
        try await world.until { if case .failed = player.seasonShelf?.episodes { true } else { false } }
        #expect(player.seasonShelf?.episodes == .failed("Your server took too long to respond. Try again."))

        player.showSeason(second)
        #expect(player.seasonShelf?.episodes == .loading)
        try await world.until { den.heldResponseCount == 1 }
        den.releaseResponses()
        let episodes = try await loadedEpisodes(player, world) { $0.first?.seasonID == second }
        #expect(episodes.map(\.name) == ["Severance S2E1", "Severance S2E2"])
        try await world.closesPlayer()
    }

    @Test("a superseded season fetch cannot overwrite a newer load for the same season")
    func supersededSeasonFetchDoesNotOverwriteLoadedEpisodes() async throws {
        let (world, den, player, controls) = try await playSeverance(episodes: [2, 2], playing: "Severance S1E1")
        let second = Self.season(2, den)
        controls.choose(.episodes)
        _ = try await loadedEpisodes(player, world)

        den.holdResponses(to: .episodes)
        player.showSeason(second)
        try await world.until { den.heldResponseCount == 1 }

        // Park request 1 while letting the retry pass straight through, then fail request 1 after
        // the retry has already loaded Season 2.
        den.holdResponses(to: .images)
        player.showSeason(second)
        let episodes = try await loadedEpisodes(player, world) { $0.first?.seasonID == second }
        #expect(episodes.map(\.name) == ["Severance S2E1", "Severance S2E2"])

        den.timeOutHeldResponses()
        try await Task.sleep(for: .milliseconds(30))
        #expect(player.seasonShelf?.episodes == .loaded(episodes))
        den.releaseResponses()
        try await world.closesPlayer()
    }

    // MARK: - Helpers

    /// Heat ten seconds in, with two chapters, and the touch controls over it.
    private static func fixture(_ name: String, _ type: String) throws -> Data {
        try Data(contentsOf: try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: type)))
    }

    private func playHeat() async throws -> (AppWorld, PlayerViewModel, PlayerTouchControls) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .chapters(of: "Heat", [("Opening", 0), ("Heist", 3600)])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10), of: .seconds(10200))
        return (world, player, world.touchControls(for: player))
    }

    /// `playing`, an episode of Severance with `episodes` per season, ten seconds in under the
    /// touch controls.
    private func playSeverance(
        episodes: [Int], playing: String, watched: (String, minutes: Int)? = nil,
        chapters: [(name: String?, seconds: Int)] = []
    ) async throws -> (AppWorld, FakeJellyfinServer, PlayerViewModel, PlayerTouchControls) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: episodes)
        if let watched { _ = den.watch(watched.0, minutes: watched.minutes) }
        if !chapters.isEmpty { _ = den.chapters(of: playing, chapters) }
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play(playing, on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10), of: .seconds(3000))
        return (world, den, player, world.touchControls(for: player))
    }

    /// A share folder holding `films` and a text file, open on screen.
    private func folderWithNotes(_ films: [String]) async throws -> (AppWorld, FileBrowseViewModel) {
        let film = try Data(contentsOf: try #require(Bundle.module.url(forResource: "Fixtures/numbered-h264", withExtension: "mp4")))
        var files = Dictionary(uniqueKeysWithValues: films.map { ($0, film) })
        files["notes.txt"] = Data("call the plumber".utf8)
        return try await PlayerPlaylistScenarios.folder(of: files)
    }

    /// Severance's `number`th season.
    private static func season(_ number: Int, _ den: FakeJellyfinServer) -> ItemID {
        ItemID(rawValue: "\(den.itemID(of: "Severance"))-season-\(number)")
    }

    /// The Episodes shelf's cards, once the shown season has loaded and `matches` them.
    private func loadedEpisodes(
        _ player: PlayerViewModel, _ world: AppWorld, matching matches: @escaping ([Episode]) -> Bool = { _ in true }
    ) async throws -> [Episode] {
        try await world.until {
            if case .loaded(let episodes) = player.seasonShelf?.episodes { matches(episodes) } else { false }
        }
        guard case .loaded(let episodes) = player.seasonShelf?.episodes else { return [] }
        return episodes
    }
}
