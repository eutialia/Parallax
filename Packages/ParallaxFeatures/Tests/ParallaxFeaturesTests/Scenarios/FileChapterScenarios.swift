import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// The chapters of a film played off a share. The chaptered fixtures hold three chapters:
/// "Opening" at the start, one with no name at 1 s, and "Finale" at 2 s.
@MainActor
@Suite("Chapters of a film on a share", .timeLimit(.minutes(1)))
struct FileChapterScenarios {
    private static let length = Duration.seconds(3)

    private static func fixture(_ name: String, _ type: String) throws -> Data {
        try Data(contentsOf: try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: type)))
    }

    private func open(
        _ name: String, _ contents: Data, beside siblings: [String: Data] = [:]
    ) async throws -> (AppWorld, PlayerViewModel) {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(named: name, contents: contents, beside: siblings)
        return (world, try await world.openPlayer())
    }

    private func plays(_ world: AppWorld, chapters: [Chapter] = []) async throws {
        try await world.streamIsReady(duration: Self.length, chapters: chapters)
        try await world.streamPlays(at: .zero, of: Self.length)
    }

    @Test("an MKV with chapters played from a share offers Chapters, and the menu lists each chapter with its name and where it starts")
    func matroskaChapters() async throws {
        let (world, player) = try await open("Heat.mkv", try Self.fixture("chaptered", "mkv"))
        try await plays(world)

        #expect(player.chips.map(\.menu).contains(.chapters))
        let menu = player.menu(.chapters)
        #expect(menu.rows.map(\.number) == ["1", "2", "3"])
        #expect(menu.rows.map(\.title) == ["Opening", "Chapter 2", "Finale"])
        #expect(menu.rows.map(\.time) == ["0:00", "0:01", "0:02"])
        #expect(player.chapterFractions == [0, 1.0 / 3, 2.0 / 3])
    }

    @Test("an MP4 whose chapters are a chapter list offers Chapters, though the engine reads none")
    func chapterListOfAnMP4() async throws {
        let (world, player) = try await open("Heat.mp4", try Self.fixture("chapter-list", "mp4"))
        #expect(world.engine.loadedAssets.last?.listsChapterTrack == false)
        try await plays(world)

        #expect(player.chips.map(\.menu).contains(.chapters))
        #expect(player.menu(.chapters).rows.map(\.title) == ["Opening", "Chapter 2", "Finale"])
        #expect(player.menu(.chapters).rows.map(\.time) == ["0:00", "0:01", "0:02"])
    }

    /// AVPlayer reads the chapter track while the film already plays, so the list lands late.
    @Test("an MP4 whose chapters are a chapter track offers Chapters, and marks them on the bar, once the engine has read the track")
    func chapterTrackOfAnMP4() async throws {
        let (world, player) = try await open("Heat.mp4", AppWorld.mp4Bytes)
        #expect(world.engine.loadedAssets.last?.listsChapterTrack == true)
        try await world.streamPlays(at: .zero, of: Self.length)
        #expect(player.chapters.isEmpty)
        #expect(!player.chips.map(\.menu).contains(.chapters))

        try await world.streamIsReady(duration: Self.length, chapters: [
            Chapter(index: 0, name: "Opening", start: .zero), Chapter(index: 1, name: nil, start: .seconds(1)),
        ])

        #expect(player.chips.map(\.menu).contains(.chapters))
        #expect(player.menu(.chapters).rows.map(\.title) == ["Opening", "Chapter 2"])
        #expect(player.chapterFractions == [0, 1.0 / 3])
    }

    @Test("a bridged film with no chapters does not ask the engine for a chapter track")
    func bridgedFilmAsksForNoChapterTrack() async throws {
        let (world, player) = try await open("Heat.mkv", try Self.fixture("three-audio-tracks", "mkv"))
        try await plays(world)

        #expect(world.engine.loadedAssets.last?.listsChapterTrack == false)
        #expect(!player.chips.map(\.menu).contains(.chapters))
    }

    @Test("a film with no chapters, opened after one with chapters, shows none of the first film's chapters")
    func nextFilmDropsTheLastOnesChapters() async throws {
        let (world, first) = try await open(
            "Heat.mkv", try Self.fixture("chaptered", "mkv"), beside: ["Ran.mp4": AppWorld.mp4Bytes])
        try await plays(world)
        #expect(first.chapters.count == 3)
        try await world.closesPlayer()
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        try await world.until { !world.app.playback.isPlayerPresent }

        let folder = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { !folder.isLoading }
        folder.play(try #require(folder.media.first { $0.displayTitle == "Ran" }))
        let second = try await world.openPlayer()
        try await plays(world)

        #expect(second.chapters.isEmpty)
        #expect(second.chapterFractions.isEmpty)
        #expect(!second.chips.map(\.menu).contains(.chapters))
    }
}
