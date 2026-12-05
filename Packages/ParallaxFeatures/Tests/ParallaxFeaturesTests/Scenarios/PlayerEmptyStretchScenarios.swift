import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// A film on a share with stretches of zeros where an unfinished download never wrote: twelve
/// seconds with a keyframe every two and 24 pictures a second, empty from 5 s to 7 s and from
/// 11 s to its end. The delivery finds a stretch when the engine fetches a segment that reaches
/// into it. The keyframe at 6 s is in the first, which ends a picture and a half past the one
/// at 8 s.
@MainActor
@Suite("Player empty stretches", .timeLimit(.minutes(1)))
struct PlayerEmptyStretchScenarios {
    private static let length = Duration.seconds(12)

    /// Opens the film, plays its first second, and has the engine fetch all of it.
    private func openBuffered() async throws -> (AppWorld, PlayerViewModel) {
        let film = try Data(contentsOf: try #require(
            Bundle.module.url(forResource: "Fixtures/numbered-h264-empty-stretches", withExtension: "mp4")))
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(contents: film)
        let player = try await world.openPlayer()
        try await world.streamIsReady(duration: Self.length)
        try await world.streamPlays(at: .seconds(1), of: Self.length)
        try await world.engineFetchesTheWholeFilm()
        try await world.until { player.emptyStretchFractions.count == 2 }
        return (world, player)
    }

    private static let resumed = 8 + 1.5 / 24

    /// The seeks the engine was asked for, which it records to a tenth of a second.
    private func seeks(_ world: AppWorld) -> [String] {
        world.engine.calls.filter { $0.hasPrefix("seek(") }
    }

    @Test("when playback reaches an empty stretch, it continues a picture past the next one that can be shown")
    func playbackSkipsAnEmptyStretch() async throws {
        let (world, _) = try await openBuffered()

        try await world.streamPlays(at: .seconds(4.9), of: Self.length)
        #expect(seeks(world).isEmpty)
        try await world.streamPlays(at: .seconds(5.2), of: Self.length)

        try await world.until { self.seeks(world) == ["seek(8.1)"] }
        // The engine's clock still reads the stretch until its seek lands.
        world.engine.push(.playing(5.4, duration: .seconds(12), provenance: .stale))
        try await world.engine.settle()
        for _ in 0..<20 { await Task.yield() }
        #expect(seeks(world) == ["seek(8.1)"])
        await world.closePlayer()
    }

    @Test("when a stretch is found, the engine is asked for a beat as playback reaches it, so the skip does not wait for the next periodic one")
    func theEngineBeatsWhereEachStretchStarts() async throws {
        let (world, _) = try await openBuffered()

        try await world.until { world.engine.calls.last { $0.hasPrefix("beat(") } == "beat(at: [5.0, 11.0])" }
        await world.closePlayer()
    }

    @Test("when I seek into an empty stretch, playback starts a picture past the next one that can be shown")
    func seekIntoAnEmptyStretchLandsPastIt() async throws {
        let (world, player) = try await openBuffered()

        await player.commitSeek(to: .seconds(6.5))

        #expect(seeks(world) == ["seek(8.1)"])
        await world.closePlayer()
    }

    @Test("when I seek onto the first picture after an empty stretch, playback starts a picture past it")
    func seekOntoTheFirstPictureAfterAStretchLandsPastIt() async throws {
        let (world, player) = try await openBuffered()

        await player.commitSeek(to: .seconds(8.02))

        #expect(seeks(world) == ["seek(8.1)"])
        await world.closePlayer()
    }

    @Test("when I seek back into an empty stretch, playback lands before it, as far before as the seek fell short of its end")
    func seekBackCrossesAnEmptyStretch() async throws {
        let (world, player) = try await openBuffered()
        try await world.streamPlays(at: .seconds(10), of: Self.length)

        await player.commitSeek(to: .seconds(6.5))

        // As far before the stretch's start at 5 s as 6.5 s is short of its end.
        #expect(seeks(world) == ["seek(3.4)"])
        await world.closePlayer()
    }

    @Test("when I step back into an empty stretch, playback lands before it, as far before as the step fell short of its end")
    func stepBackCrossesAnEmptyStretch() async throws {
        let (world, player) = try await openBuffered()
        try await world.streamPlays(at: .seconds(8.5), of: Self.length)

        player.scheduleSeek(to: 7.5)
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)

        // As far before the stretch's start at 5 s as 7.5 s is short of its end.
        try await world.until { self.seeks(world) == ["seek(4.4)"] }
        await world.closePlayer()
    }

    @Test("when an empty stretch runs to the end of the file, playback goes to the end of the film")
    func stretchToTheEndGoesToTheEnd() async throws {
        let (world, _) = try await openBuffered()

        try await world.streamPlays(at: .seconds(11.3), of: Self.length)

        try await world.until { self.seeks(world) == ["seek(12.0)"] }
        await world.closePlayer()
    }

    @Test("the seek bar marks each empty stretch, from its first empty picture to where playback resumes")
    func seekBarMarksEmptyStretches() async throws {
        let (world, player) = try await openBuffered()

        let marks = player.emptyStretchFractions
        let expected = [5.0 / 12...Self.resumed / 12, 11.0 / 12...1.0]
        #expect(marks.count == expected.count && zip(marks, expected).allSatisfy {
            abs($0.lowerBound - $1.lowerBound) < 0.001 && abs($0.upperBound - $1.upperBound) < 0.001
        }, "\(marks)")
        await world.closePlayer()
    }
}
