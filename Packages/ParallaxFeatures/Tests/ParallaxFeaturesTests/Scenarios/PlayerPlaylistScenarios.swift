import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import Testing

/// Moving between the videos around the one playing, and the share folder's list over time.
@MainActor
@Suite("Player playlist", .timeLimit(.minutes(1)))
struct PlayerPlaylistScenarios {
    // MARK: Switching

    @Test("choosing a card plays that item in the same player, and the one before it saves its position as closing would")
    func cardSwitches() async throws {
        let (world, folder) = try await Self.folderByName(["Alpha.mp4", "Beta.mp4", "Gamma.mp4"])
        let (alpha, gamma) = (folder.media[0], folder.media[2])
        let unwatched = await folder.tile(for: alpha)
        folder.play(alpha)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(8.5), of: .seconds(12))

        await player.play(.video(gamma))
        try await Self.plays("Gamma", player, world, engine: 2)

        #expect(world.player === player)
        #expect(world.app.playback.request != nil)
        let watched = await folder.tile(for: alpha)
        #expect(watched.text.footer?.progress == 8.5 / 12)
        #expect(watched.artwork != unwatched.artwork)
        await world.closePlayer()
    }

    @Test("next and previous play the neighbouring video in a share folder, previous disabled on the first and next on the last")
    func shareNeighbours() async throws {
        let (world, folder) = try await Self.folderByName(["Alpha.mp4", "Beta.mp4", "Gamma.mp4"])
        folder.play(folder.media[1])
        let player = try await world.openPlayer()
        #expect(player.previousButton == PlayerTransportButton(accessibilityLabel: "Previous video", isEnabled: true))
        #expect(player.nextButton == PlayerTransportButton(accessibilityLabel: "Next video", isEnabled: true))

        await player.playNext()
        try await Self.plays("Gamma", player, world, engine: 2)
        #expect(player.nextButton?.isEnabled == false)
        #expect(player.previousButton?.isEnabled == true)

        await player.playPrevious()
        try await Self.plays("Beta", player, world, engine: 3)
        await player.playPrevious()
        try await Self.plays("Alpha", player, world, engine: 4)
        #expect(player.previousButton?.isEnabled == false)
        #expect(player.nextButton?.isEnabled == true)
        await world.closePlayer()
    }

    @Test("a share film alone in its folder shows no previous or next")
    func loneFilmHasNoNeighbours() async throws {
        let (world, folder) = try await Self.folderByName(["Alpha.mp4"])
        folder.play(folder.media[0])
        let player = try await world.openPlayer()
        #expect(player.previousButton == nil)
        #expect(player.nextButton == nil)
        await world.closePlayer()
    }

    @Test("next on a season's last episode plays the next season's first, and previous on a first episode plays the previous season's last")
    func crossSeasonNeighbours() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2, 2])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Severance S1E2")), in: try await world.session(on: den))
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode?.name == "Severance S2E1" }
        #expect(player.previousEpisode?.name == "Severance S1E1")

        await player.playNext()
        try await Self.plays("1. Severance S2E1", player, world, engine: 2)
        try await world.until { player.previousEpisode?.name == "Severance S1E2" }
        #expect(player.nextEpisode?.name == "Severance S2E2")

        await player.playPrevious()
        try await Self.plays("2. Severance S1E2", player, world, engine: 3)
        await world.closePlayer()
    }

    @Test("after a switch the title, chapters, audio and subtitles are the new item's, and closing refreshes both items' tiles")
    func switchCarriesTheNewItem() async throws {
        let line = Data("1\n00:00:01,000 --> 00:00:04,000\nThe heat is on.\n".utf8)
        let (world, folder) = try await Self.folder(of: [
            "Alpha.mkv": try Self.fixture("chaptered", "mkv"), "Alpha.en.srt": line,
            "Beta.mkv": try Self.fixture("three-audio-tracks", "mkv"), "Beta.ja.srt": line,
        ])
        folder.sortField = .name
        try await world.until { folder.media.map(\.displayTitle) == ["Alpha", "Beta"] }
        folder.play(folder.media[0])
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(3))
        #expect(player.chapterCards.map(\.text.title) == ["Opening", "Chapter 2", "Finale"])
        #expect(player.availableSubtitleTracks.map(\.languageCode) == ["en"])

        await player.playNext()
        try await Self.plays("Beta", player, world, engine: 2)
        let english = AudioTrack(id: .avKitOption(0), displayName: "English", languageCode: "en")
        let japanese = AudioTrack(id: .avKitOption(1), displayName: "Japanese", languageCode: "ja")
        try await world.streamIsReady(
            duration: .seconds(2), tracks: TrackInventory(audio: [english, japanese], subtitles: [], selectedAudioID: english.id))
        try await world.streamPlays(at: .seconds(1), of: .seconds(2))

        #expect(!player.shelfTabs.contains(.chapters))
        #expect(player.chapterFractions.isEmpty)
        #expect(player.availableSubtitleTracks.map(\.languageCode) == ["ja"])
        #expect(player.menu(.audio).rows.filter(\.isEnabled).map(\.detail) == ["Dolby Digital · 5.1", "DTS · 5.1"])
        let revision = folder.tileRevision
        try await world.closePlayerAndSlideOut()
        #expect(folder.tileRevision != revision)
    }

    @Test("a failed switch away from a chaptered share film drops the previous film's chapters")
    func failedFileSwitchClearsPreviousChapters() async throws {
        let (world, folder) = try await Self.folder(of: [
            "Alpha.mkv": try Self.fixture("chaptered", "mkv"),
            "Beta.mkv": try Self.fixture("three-audio-tracks", "mkv"),
        ])
        folder.sortField = .name
        try await world.until { folder.media.map(\.displayTitle) == ["Alpha", "Beta"] }
        folder.play(folder.media[0])
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(3))
        #expect(player.chapters.count == 3)

        world.nas.setContents(Data(), atPath: "Beta.mkv")
        await player.playNext()
        try await world.until { if case .failed = player.phase { true } else { false } }

        #expect(player.chapters.isEmpty)
        #expect(player.chapterCards.isEmpty)
        await world.closePlayer()
    }

    @Test("a switch chosen while a slow share is still answering for another replaces it at once, and only the last one plays")
    func laterSwitchWins() async throws {
        let (world, folder) = try await Self.folderByName(["Alpha.mp4", "Beta.mp4", "Gamma.mp4"])
        let (beta, gamma) = (folder.media[1], folder.media[2])
        folder.play(folder.media[0])
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(12))

        let gate = world.nas.fileGate
        let held = await gate.arrivalCount
        await gate.close()
        let toBeta = Task { await player.play(.video(beta)) }
        await gate.awaitArrivals(held + 1)
        // Immediate, so Gamma is chosen while Beta is still held.
        let toGamma = Task.immediate { await player.play(.video(gamma)) }
        // Gamma's file is opened while Beta's reads are still unanswered.
        try await world.until { () async in world.nas.openedPaths.contains { $0.hasSuffix("Gamma.mp4") } }
        await gate.open()
        await toBeta.value
        await toGamma.value

        try await Self.plays("Gamma", player, world, engine: 2)
        #expect(world.engines.count == 2)
        await world.closePlayer()
    }

    @Test("choosing another video while Try Again is still opening the failed one plays the chosen one")
    func switchReplacesTryAgain() async throws {
        let (world, folder) = try await Self.folderByName(["Alpha.mp4", "Beta.mp4"])
        folder.play(folder.media[0])
        let player = try await world.openPlayer()
        world.streamFailsToDecode()
        try await world.until { if case .failed = player.phase { true } else { false } }

        let gate = world.nas.operationGate
        let held = await gate.arrivalCount
        await gate.close()
        let retrying = Task { await player.retry() }
        await gate.awaitArrivals(held + 1)
        // Immediate, so the choice is made while Try Again is still held.
        let switching = Task.immediate { await player.play(.video(folder.media[1])) }
        await gate.open()
        await retrying.value
        await switching.value

        try await Self.plays("Beta", player, world, engine: 2)
        try await world.streamPlays(at: .seconds(1), of: .seconds(12))
        let open = try #require(await player.debugPanel().sections.first { $0.title == "Open" })
        #expect(open.rows.last?.value == "the next episode")
        await world.closePlayer()
    }

    @Test("the player closes at once while a slow share is still answering the film's opening read")
    func closesDuringASlowOpen() async throws {
        let (world, folder) = try await Self.folderByName(["Alpha.mp4"])
        let gate = world.nas.fileGate
        let held = await gate.arrivalCount
        await gate.close()
        folder.play(folder.media[0])
        let opening = Task { try? await world.openPlayer() }
        await gate.awaitArrivals(held + 1)

        let closing = world.dismissPlayer()
        opening.cancel()
        try await world.ends(closing)

        #expect(world.engines.count == 0)
        await gate.open()
    }

    @Test("a share film that plays to its end starts the next video in the folder, and the last one closes the player")
    func shareFilmRollsOn() async throws {
        let (world, folder) = try await Self.folderByName(["Alpha.mp4", "Beta.mp4"])
        folder.play(folder.media[0])
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(11.9), of: .seconds(12))

        world.streamEnds()
        try await Self.plays("Beta", player, world, engine: 2)
        try await world.streamPlays(at: .seconds(11.9), of: .seconds(12))

        world.streamEnds()
        try await world.until { world.app.playback.request == nil }
        #expect(world.engines.count == 2)
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        try await world.until { !world.app.playback.isPlayerPresent }
        #expect(await folder.tile(for: folder.media[0]).badge != .none)
    }

    // MARK: The share list over time

    @Test("the list keeps the sort the grid had when the film started while the player is open")
    func listKeepsItsSort() async throws {
        let (world, folder) = try await Self.folderByName(["Alpha.mp4", "Beta.mp4", "Gamma.mp4"])
        folder.play(folder.media[1])
        let player = try await world.openPlayer()

        folder.refresh()
        try await world.until { !folder.isRefreshing }
        #expect(player.previousInList?.id == folder.media[0].id)
        #expect(player.nextInList?.id == folder.media[2].id)
        await world.closePlayer()
    }

    @Test("a file added while the player is open appears in its sorted place when the Videos shelf next opens, a removed one leaves, and the playing film stays")
    func listFollowsTheFolder() async throws {
        let (world, folder) = try await Self.folderByName(["Alpha.mp4", "Beta.mp4", "Gamma.mp4"])
        folder.play(folder.media[1])
        let player = try await world.openPlayer()
        let controls = world.touchControls(for: player)
        let film = try Self.film()
        world.nas.setFolder(["Alpha.mp4", "Bravo.mp4"].enumerated().map { day, name in
            FileEntry(name: name, isDirectory: false, size: Int64(film.count), modifiedAt: nil,
                      createdAt: Date(timeIntervalSince1970: Double(day) * 86_400))
        }, share: "Media")
        world.nas.setContents(film, atPath: "Bravo.mp4")
        #expect(player.shelfVideos.map(\.displayTitle) == ["Alpha", "Beta", "Gamma"])

        controls.choose(.videos)
        try await world.until { player.shelfVideos.map(\.displayTitle) == ["Alpha", "Beta", "Bravo"] }
        #expect(player.previousInList?.id == player.shelfVideos[0].id)
        #expect(player.nextInList?.id == player.shelfVideos[2].id)
        try await world.closesPlayer()
    }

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

    /// `folder(of:)`, sorted by name.
    static func folderByName(_ names: [String]) async throws -> (AppWorld, FileBrowseViewModel) {
        let (world, folder) = try await folder(of: names)
        folder.sortField = .name
        try await world.until { folder.media.map(\.displayTitle) == names.map { String($0.prefix { $0 != "." }) } }
        return (world, folder)
    }

    /// A share folder holding `files`, created a day apart in name order, launched and open on
    /// screen.
    static func folder(of files: [String: Data]) async throws -> (AppWorld, FileBrowseViewModel) {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        let names = files.keys.sorted()
        world.nas.setFolder(names.enumerated().map { day, name in
            FileEntry(name: name, isDirectory: false, size: Int64(files[name]!.count), modifiedAt: nil,
                      createdAt: Date(timeIntervalSince1970: Double(day) * 86_400))
        }, share: "Media")
        files.forEach { world.nas.setContents($1, atPath: $0) }
        let folder = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { !folder.media.isEmpty }
        return (world, folder)
    }

    /// The player shows `title`, on the `engine`th engine the app built, told to play.
    static func plays(_ title: String, _ player: PlayerViewModel, _ world: AppWorld, engine: Int) async throws {
        try await world.until { player.title == title && world.engines.count == engine && world.engine.calls.contains("play") }
    }

    private static func fixture(_ name: String, _ type: String) throws -> Data {
        try Data(contentsOf: try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: type)))
    }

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
