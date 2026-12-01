import CoreMedia
import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

@MainActor
@Suite("Player transport", .timeLimit(.minutes(1)))
struct PlayerTransportScenarios {
    private static let runtime = Duration.seconds(170 * 60)
    private static let target = CMTime(seconds: 3000, preferredTimescale: 600)

    /// Heat playing at 600 s on the Den, direct play.
    private func playingHeat() async throws -> (AppWorld, PlayerViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        return (world, player)
    }

    /// The lock screen's Pause, landed on the engine.
    private func pauseFromTheLockScreen(_ world: AppWorld) async throws {
        try world.pressOnTheLockScreen(.pause)
        try await world.until { !world.engine.isPlayingNow }
    }

    // MARK: - Intent

    @Test("a pause, a stall or a stale beat from the engine leaves the play/pause glyph on what the user last asked for")
    func engineBeatsNeverMoveTheGlyph() async throws {
        let (world, player) = try await playingHeat()

        try await world.streamPauses(at: .seconds(600), of: Self.runtime)
        #expect(!player.isPlaying)
        #expect(player.desiredPlaying)
        #expect(player.phase == .playing)
        try await world.streamBuffers(at: .seconds(601), of: Self.runtime)
        #expect(player.desiredPlaying)
        try await world.streamPlays(at: .seconds(602), of: Self.runtime)
        #expect(player.isPlaying)

        try world.pressOnTheLockScreen(.pause)
        try await world.streamPlays(at: .seconds(603), of: Self.runtime)
        #expect(player.isPlaying)
        #expect(!player.desiredPlaying)
    }

    @Test("the play/pause glyph flips on the press, before the engine has answered")
    func thePressFlipsTheGlyphAtOnce() async throws {
        let (world, player) = try await playingHeat()
        let mark = world.engine.calls.count

        player.togglePlayPause()
        #expect(!player.desiredPlaying)
        try await world.until { !world.engine.isPlayingNow }
        player.togglePlayPause()
        #expect(player.desiredPlaying)
        try await world.until { world.engine.isPlayingNow }

        #expect(Array(world.engine.calls.dropFirst(mark)) == ["pause", "play"])
    }

    @Test("a burst of presses reaches the engine as the last one alone")
    func aBurstOfPressesEndsOnTheLast() async throws {
        let (world, player) = try await playingHeat()
        let mark = world.engine.calls.count

        player.togglePlayPause()
        player.togglePlayPause()
        player.togglePlayPause()
        #expect(!player.desiredPlaying)
        try await world.until { !world.engine.isPlayingNow }
        try await world.closesPlayer()

        #expect(Array(world.engine.calls.dropFirst(mark)) == ["pause", "pause", "teardown"])
    }

    enum Surface: CaseIterable { case button, lockScreen }

    /// AVKit can pause on its own (an interruption, a scrub's still frame), and the lock screen's
    /// rate follows it while the glyph still draws playing.
    @Test("a press after the engine paused on its own pauses, as the glyph promised", arguments: Surface.allCases)
    func aPressAfterTheEnginePausedItselfPauses(from surface: Surface) async throws {
        let (world, player) = try await playingHeat()
        try await world.streamPauses(at: .seconds(600), of: Self.runtime)
        #expect(world.nowPlaying.shown?.rate == 0)
        #expect(player.desiredPlaying)
        let mark = world.engine.calls.count

        switch surface {
        case .button: player.togglePlayPause()
        case .lockScreen: try world.pressOnTheLockScreen(.toggle)
        }

        #expect(!player.desiredPlaying)
        try await world.until { world.engine.calls.count > mark }
        #expect(Array(world.engine.calls.dropFirst(mark)) == ["pause"])
    }

    @Test("a drag holds the picture, not the glyph, and its commit plays on from the target")
    func aDragHoldsThePictureNotTheGlyph() async throws {
        let (world, player) = try await playingHeat()
        let mark = world.engine.calls.count

        player.beginScrubHold()
        player.beginPreview(at: Self.target)
        try await world.until { world.engine.calls.count > mark }
        #expect(!world.engine.isPlayingNow)
        try await world.streamPauses(at: .seconds(600), of: Self.runtime)
        #expect(player.desiredPlaying)

        await player.commitSeek(to: Self.target)
        try await world.until { world.engine.isPlayingNow }
        try await world.engine.settle()

        #expect(player.desiredPlaying)
        #expect(Array(world.engine.calls.dropFirst(mark)) == ["pause", "seek(3000.0)", "play"])
    }

    enum Intent: CaseIterable { case playing, paused }

    @Test("a commit plays on or stays paused by what the user asked for, whatever the last beat said",
          arguments: Intent.allCases)
    func aCommitFollowsTheIntentNotTheLastBeat(_ intent: Intent) async throws {
        let (world, player) = try await playingHeat()
        switch intent {
        case .playing:
            try await world.streamPauses(at: .seconds(600), of: Self.runtime)
        case .paused:
            try await pauseFromTheLockScreen(world)
            try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        }
        let mark = world.engine.calls.count

        await player.commitSeek(to: Self.target)
        try await world.until { world.engine.calls.count == mark + 2 }

        #expect(Array(world.engine.calls.dropFirst(mark)) == ["seek(3000.0)", intent == .playing ? "play" : "pause"])
        #expect(world.engine.isPlayingNow == (intent == .playing))
    }

    /// Where a press lands against a drag's commit. The commit can sit inside the engine's seek
    /// for seconds while the target's segment downloads.
    enum PressPoint: CaseIterable { case duringDrag, afterCommitDispatch, insideSeek, afterSeekLands }

    @Test("a press made anywhere around a drag's commit leaves the engine where the press asked",
          arguments: PressPoint.allCases)
    func aPressAroundACommitWins(at point: PressPoint) async throws {
        let (world, player) = try await playingHeat()
        let mark = world.engine.calls.count

        player.beginScrubHold()
        player.beginPreview(at: Self.target)
        if point == .duringDrag { player.togglePlayPause() }
        world.engine.hold(.seek)
        let commit = Task { await player.commitSeek(to: Self.target) }
        if point == .afterCommitDispatch { player.togglePlayPause() }
        await waitUntil("the commit never reached the engine's seek") { world.engine.hasParked(.seek) }
        if point == .insideSeek { player.togglePlayPause() }
        world.engine.release(.seek)
        try await world.ends(commit)
        if point == .afterSeekLands { player.togglePlayPause() }

        #expect(!player.desiredPlaying)
        try await world.until {
            let afterSeek = world.engine.calls.dropFirst(mark).drop { $0 != "seek(3000.0)" }
            return afterSeek.last == "pause"
        }
        #expect(!world.engine.isPlayingNow)
    }

    enum DragEnd: CaseIterable { case commit, cancel }

    @Test("a commit that lands under the next drag leaves the picture frozen until that drag ends",
          arguments: DragEnd.allCases)
    func aCommitUnderTheNextDragLeavesTheHoldToIt(end: DragEnd) async throws {
        let (world, player) = try await playingHeat()
        player.beginScrubHold()
        player.beginPreview(at: Self.target)
        world.engine.hold(.seek)
        let first = Task { await player.commitSeek(to: Self.target) }
        await waitUntil("the commit never reached the engine's seek") { world.engine.hasParked(.seek) }

        let second = CMTime(seconds: 4000, preferredTimescale: 600)
        player.beginScrubHold()
        player.beginPreview(at: second)
        let mark = world.engine.calls.count
        world.engine.release(.seek)
        try await world.ends(first)
        try await world.engine.settle()
        #expect(!world.engine.isPlayingNow, "the first commit resumed playback under the second drag")

        switch end {
        case .commit:
            await player.commitSeek(to: second)
        case .cancel:
            player.cancelPreview()
            player.endScrubHold()
        }
        try await world.until { world.engine.isPlayingNow }

        #expect(world.engine.calls.dropFirst(mark).filter { $0 == "play" } == ["play"])
    }

    @Test("ending a drag without a commit puts the transport where the latest press left it",
          arguments: Intent.allCases, [false, true])
    func endingADragFollowsTheLatestPress(from intent: Intent, pressed: Bool) async throws {
        let (world, player) = try await playingHeat()
        if intent == .paused { try await pauseFromTheLockScreen(world) }
        let beforeHold = world.engine.calls.count
        player.beginScrubHold()
        player.beginPreview(at: Self.target)
        try await world.until { world.engine.calls.count > beforeHold }
        #expect(!world.engine.isPlayingNow)
        if pressed {
            let beforePress = world.engine.calls.count
            try world.pressOnTheLockScreen(.toggle)
            try await world.until { world.engine.calls.count > beforePress }
            #expect(!world.engine.isPlayingNow, "the press took the picture back from the drag")
        }
        let expected = (intent == .playing) != pressed
        #expect(player.desiredPlaying == expected)
        let mark = world.engine.calls.count

        player.cancelPreview()
        player.endScrubHold()
        try await world.until { world.engine.calls.count > mark }

        #expect(Array(world.engine.calls.dropFirst(mark)) == [expected ? "play" : "pause"])
    }

    @Test("a film that plays to its end slides out with the play glyph, before its teardown runs")
    func theEndDropsThePlayIntent() async throws {
        let (world, player) = try await playingHeat()
        let ended = world.engine
        ended.hold(.teardown)

        world.streamEnds()

        try await world.until { world.app.playback.request == nil }
        await waitUntil("the closing player never reached its engine's teardown") { ended.hasParked(.teardown) }
        #expect(!player.desiredPlaying)
        ended.release(.teardown)
    }

    // MARK: - The exit fence
    //
    // `beginExit` alone is the close button's fence with the player still on screen, as it
    // stays for the whole slide-out; `AppWorld`'s dismissal unmounts it at once.

    @Test("a commit landing after the close button moves neither the engine nor the bar",
          arguments: Intent.allCases)
    func aCommitAfterTheCloseButtonTouchesNothing(_ intent: Intent) async throws {
        let (world, player) = try await playingHeat()
        if intent == .paused { try await pauseFromTheLockScreen(world) }
        let exitAt = world.engine.calls.count
        player.beginExit()
        try await world.until { world.engine.calls.dropFirst(exitAt).contains("pause") }
        let mark = world.engine.calls.count

        await player.commitSeek(to: Self.target)

        #expect(CMTimeGetSeconds(player.currentPosition) == 600)
        #expect(player.seekSpan == nil)
        #expect(world.nowPlaying.shown?.position == 600)
        try await world.closesPlayer()
        #expect(Array(world.engine.calls.dropFirst(mark)) == ["teardown"])
    }

    @Test("a commit waiting on its seek when the close button lands never resumes playback")
    func aCommitInsideItsSeekNeverResumesAfterTheCloseButton() async throws {
        let (world, player) = try await playingHeat()
        let mark = world.engine.calls.count
        world.engine.hold(.seek)
        let commit = Task { await player.commitSeek(to: Self.target) }
        await waitUntil("the commit never reached the engine's seek") { world.engine.hasParked(.seek) }

        player.beginExit()
        world.engine.release(.seek)
        try await world.ends(commit)
        try await world.closesPlayer()

        #expect(Array(world.engine.calls.dropFirst(mark)) == ["seek(3000.0)", "pause", "teardown"])
    }

    @Test("a burst of seek taps still gathering when the close button lands is dropped")
    func aSeekBurstDiesWithTheCloseButton() async throws {
        let (world, player) = try await playingHeat()
        let mark = world.engine.calls.count
        player.scheduleSeek(to: 3000)
        try #require(player.pendingSeekTarget == 3000)

        player.beginExit()
        #expect(player.pendingSeekTarget == nil)
        player.flushPendingSeek()
        try await world.closesPlayer()

        #expect(Array(world.engine.calls.dropFirst(mark)) == ["pause", "teardown"])
    }

    @Test("a lock-screen play or pause after the close button changes nothing", arguments: Intent.allCases)
    func aRemoteCommandAfterTheCloseButtonIsIgnored(_ intent: Intent) async throws {
        let (world, player) = try await playingHeat()
        if intent == .paused { try await pauseFromTheLockScreen(world) }
        let exitAt = world.engine.calls.count
        player.beginExit()
        try await world.until { world.engine.calls.dropFirst(exitAt).contains("pause") }
        let mark = world.engine.calls.count

        switch intent {
        case .playing: try world.pressOnTheLockScreen(.pause)
        case .paused: try world.pressOnTheLockScreen(.play)
        }

        #expect(player.desiredPlaying == (intent == .playing))
        try await world.closesPlayer()
        #expect(Array(world.engine.calls.dropFirst(mark)) == ["teardown"])
    }

    @Test("a lock-screen play still on its way to the engine when the close button lands never plays")
    func aRemotePlayQueuedBeforeTheCloseButtonIsDropped() async throws {
        let (world, player) = try await playingHeat()
        try await pauseFromTheLockScreen(world)
        let mark = world.engine.calls.count

        try world.pressOnTheLockScreen(.play)
        player.beginExit()
        try await world.closesPlayer()

        #expect(Array(world.engine.calls.dropFirst(mark)) == ["pause", "teardown"])
    }

    // MARK: - The frozen surface

    @Test("the frame the close button froze stays up through late beats, a failure and the teardown",
          arguments: Intent.allCases)
    func theExitFreezeOutlastsLateBeats(_ late: Intent) async throws {
        let (world, player) = try await playingHeat()
        let surface = SurfaceRecorder(on: player)

        player.beginExit()
        #expect(surface.freezes == 1)
        switch late {
        case .playing: try await world.streamPlays(at: .seconds(601), of: Self.runtime)
        case .paused: try await world.streamPauses(at: .seconds(601), of: Self.runtime)
        }
        world.streamFailsToDecode()
        try await world.engine.settle()
        #expect(surface.unfreezes == 0)
        try await world.closesPlayer()

        #expect(surface.freezes == 1)
        #expect(surface.unfreezes == 0)
    }

    @Test("skipping to the next episode while a track switch holds the frame lets go of it")
    func theNextEpisodeLetsGoOfAReloadsFrozenFrame() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .streams("Severance S1E1", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English"),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode?.name == "Severance S1E2" }
        try await world.streamPlays(at: .seconds(600), of: .seconds(50 * 60))
        let surface = SurfaceRecorder(on: player)
        let english = try #require(player.availableAudioTracks.last)
        try await world.ends(Task { await player.selectAudioTrack(english) })
        #expect(surface.freezes == 1)
        #expect(surface.unfreezes == 0)

        try await world.ends(Task { await player.playNextEpisode() })

        #expect(player.title == "2. Severance S1E2")
        #expect(surface.unfreezes == 1)
    }
}

/// The video host's freeze and unfreeze, installed on the player as `PlayerView` installs them.
@MainActor
private final class SurfaceRecorder {
    private(set) var freezes = 0
    private(set) var unfreezes = 0

    init(on player: PlayerViewModel) {
        player.freezeSurfaceAction = { [weak self] in self?.freezes += 1 }
        player.unfreezeSurfaceAction = { [weak self] in self?.unfreezes += 1 }
    }
}

private enum LockScreenCommand { case play, pause, toggle }

private extension AppWorld {
    /// A lock-screen or headset press, through the remote command the player registered.
    func pressOnTheLockScreen(_ command: LockScreenCommand) throws {
        let registered = switch command {
        case .play: nowPlaying.onPlay
        case .pause: nowPlaying.onPause
        case .toggle: nowPlaying.onToggle
        }
        let press = try #require(registered)
        press()
    }
}
