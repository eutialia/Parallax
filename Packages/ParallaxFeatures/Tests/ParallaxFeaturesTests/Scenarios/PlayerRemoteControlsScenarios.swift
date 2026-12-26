import CoreMedia
import Foundation
import Observation
import os
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// The remote-driven player's HUD over a film: when it folds to the clean floor by itself, what
/// Back does, and how long the floor's bar stays after a seek.
@MainActor
@Suite("Remote player controls", .timeLimit(.minutes(1)))
struct PlayerRemoteControlsScenarios {
    private static let runtime = Duration.seconds(10200)
    private static let idle = Duration.seconds(4)

    private func openHeat() async throws -> (AppWorld, PlayerViewModel, PlayerRemoteControls) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .chapters(of: "Heat", [("Opening", 0), ("Heist", 3600)])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        let controls = world.remoteControls(for: player)
        return (world, player, controls)
    }

    /// Heat playing on the clean floor, with the HUD summoned over it by a press up.
    private func openPlaying() async throws -> (AppWorld, PlayerViewModel, PlayerRemoteControls) {
        let (world, player, controls) = try await openHeat()
        try await world.streamPlays(at: .seconds(10), of: Self.runtime)
        try await world.until { controls.state == .floor }
        controls.send(.click(.up))
        #expect(controls.state == .fullHUD)
        try await world.clock.waitForSleep(dueIn: Self.idle)
        return (world, player, controls)
    }

    @Test("the full HUD shows over the load and drops to the clean floor as playback begins; summoned again, it folds 4 s after")
    func hudFoldsFourSecondsAfterItIsSummoned() async throws {
        let (world, _, controls) = try await openHeat()
        try await world.until { controls.state == .fullHUD }
        #expect(!controls.takesRemotePresses)

        try await world.streamPlays(at: .seconds(10), of: Self.runtime)
        try await world.until { controls.state == .floor }
        controls.send(.click(.up))
        try await world.clock.waitForSleep(dueIn: Self.idle)
        world.clock.advance(by: .seconds(3))

        #expect(world.clock.pendingSleeps.contains(.seconds(1)))
        #expect(controls.state == .fullHUD)
        world.clock.advance(by: .seconds(1))
        try await world.until { controls.state == .floor }
        #expect(controls.segmentPromptEnabled)
        #expect(controls.takesRemotePresses)
    }

    @Test("remote activity under the HUD starts its 4 s again")
    func activityKeepsTheHUDUp() async throws {
        let (world, _, controls) = try await openPlaying()
        world.clock.advance(by: .seconds(3))

        controls.noteActivity()
        try await world.clock.waitForSleep(dueIn: Self.idle)
        world.clock.advance(by: .seconds(3))
        await letTimersRun()

        #expect(world.clock.pendingSleeps.contains(.seconds(1)))
        #expect(controls.state == .fullHUD)
    }

    @Test("an open menu keeps the HUD up, however the remote moves in it; closing it starts the 4 s again")
    func openMenuKeepsTheHUDUp() async throws {
        let (world, _, controls) = try await openPlaying()

        controls.open(.speed)
        controls.noteActivity()
        await letTimersRun()
        world.clock.advance(by: Self.idle)
        await letTimersRun()

        #expect(controls.state == .fullHUD)
        #expect(controls.interaction.panel?.kind == .speed)
        #expect(!controls.takesRemotePresses)
        controls.closeMenu()
        try await world.clock.waitForSleep(dueIn: Self.idle)
        world.clock.advance(by: Self.idle)
        try await world.until { controls.state == .floor }
    }

    @Test("Back closes an open menu first, then folds the HUD to the floor, then closes the player")
    func backPeelsOneLayer() async throws {
        let (world, _, controls) = try await openPlaying()
        controls.open(.speed)

        controls.back()
        #expect(controls.interaction.panel == nil)
        #expect(controls.state == .fullHUD)

        controls.back()
        #expect(controls.state == .floor)

        controls.back()
        try await world.until { world.app.playback.request == nil }
    }

    @Test("a click on the empty surface under the HUD closes the open menu and the debug sheet, and the HUD folds 4 s later")
    func aClickOnTheSurfaceClosesEverything() async throws {
        let (world, _, controls) = try await openPlaying()
        controls.debugSheetChanged(open: true)
        controls.open(.audio)
        world.clock.advance(by: .seconds(1))

        controls.closeAll()

        #expect(controls.interaction.panel == nil)
        #expect(!controls.interaction.debugOpen)
        #expect(controls.state == .fullHUD)
        try await world.clock.waitForSleep(dueIn: Self.idle)
        world.clock.advance(by: Self.idle)
        try await world.until { controls.state == .floor }
    }

    @Test("the paused glyph's place holds the clean floor of a playing film: not over the load, the HUD, a swipe's dimmed bar, a stall, or the film's end")
    func thePausedGlyphHoldsTheCleanFloor() async throws {
        let (world, player, controls) = try await openHeat()
        try await world.until { controls.state == .fullHUD }
        #expect(!controls.showsPausedOverlay)

        try await world.streamPlays(at: .seconds(10), of: Self.runtime)
        try await world.until { controls.state == .floor }
        #expect(controls.showsPausedOverlay)

        controls.send(.click(.up))
        #expect(!controls.showsPausedOverlay)
        controls.back()
        #expect(controls.showsPausedOverlay)

        controls.pan(.swipeHorizontal(deltaProgress: 0.25))
        #expect(!controls.showsPausedOverlay)
        controls.send(.menu)
        #expect(controls.showsPausedOverlay)

        try await stalls(world, at: 10)
        #expect(!controls.showsPausedOverlay)
        try await world.streamPlays(at: .seconds(10190), of: Self.runtime)
        #expect(controls.showsPausedOverlay)

        world.streamEnds()
        try await world.until { player.playbackDidComplete }
        #expect(!controls.showsPausedOverlay)
    }

    /// The engine runs dry fetching for a seek it made itself, which puts the stall ring up at once.
    private func stalls(_ world: AppWorld, at seconds: Double) async throws {
        world.engine.push(.buffering(seconds, duration: .seconds(10200), provenance: .stale))
        try await world.engine.settle()
    }

    @Test("Back before the film has started closes the player")
    func backBeforePlaybackCloses() async throws {
        let (world, _, controls) = try await openHeat()
        try await world.until { controls.state == .fullHUD }

        controls.back()

        #expect(world.app.playback.request == nil)
    }

    @Test("a click on the floor seeks 10 s on once the clicks settle; the bar lands, then stays its landing time before it goes")
    func floorClickSeekLandsAndItsBarLingers() async throws {
        let (world, player, controls) = try await openHeat()
        try await world.streamPlays(at: .seconds(10), of: Self.runtime)
        try await world.until { controls.state == .floor }

        controls.send(.click(.right))
        #expect(controls.showsFloorScrubBar)
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { world.engine.calls.contains("seek(20.0)") }
        try await world.streamPlays(at: .seconds(20), of: Self.runtime)
        try await world.until { player.seekSpan == nil && controls.state == .floor }

        #expect(controls.landingLingers)
        #expect(controls.showsFloorScrubBar)
        try await world.clock.waitForSleep(dueIn: AppWorld.landing)
        world.clock.advance(by: AppWorld.landing)
        try await world.until { !controls.landingLingers }
        #expect(!controls.showsFloorScrubBar)
    }

    @Test("a chapter picked while a scrubber step's seek waits drops that seek, so playback stays at the chapter")
    func chapterPickDropsThePendingClickSeek() async throws {
        let (world, player, controls) = try await openPlaying()
        controls.scrubberFocusChanged(true)
        controls.step(.right)
        try #require(player.pendingSeekTarget != nil)

        controls.seek(to: try #require(player.chapterCards.last))
        try await world.until { world.engine.calls.contains("seek(3600.0)") }
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.engine.settle()

        #expect(player.pendingSeekTarget == nil)
        #expect(!world.engine.calls.contains("seek(20.0)"))
    }

    @Test("a speed picked from its panel plays at that speed, closes the panel and leaves the HUD up")
    func speedPickClosesThePanel() async throws {
        let (world, player, controls) = try await openPlaying()
        controls.open(.speed)

        controls.pick(try #require(player.menu(.speed).rows.first { $0.title == "1.5×" }))

        #expect(controls.interaction.panel == nil)
        #expect(controls.state == .fullHUD)
        try await world.until { world.engine.rate == 1.5 }
        try await world.closesPlayer()
    }

    // MARK: - Scrubbing on the floor

    /// Heat playing at `position` on the clean floor. A quarter of the way in is 2550 s.
    private func openOnTheFloor(at position: Duration) async throws -> (AppWorld, PlayerViewModel, PlayerRemoteControls) {
        let (world, player, controls) = try await openHeat()
        try await world.streamPlays(at: position, of: Self.runtime)
        try await world.until { controls.state == .floor }
        return (world, player, controls)
    }

    /// Lets a timer just armed park on the clock, or one the clock just woke run its body.
    private func letTimersRun() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private func seeks(_ world: AppWorld) -> [String] {
        world.engine.calls.filter { $0.hasPrefix("seek(") }
    }

    @Test("a swipe on the floor holds the picture under the dimmed lone bar and moves it as far as the swipe; Select seeks there and plays on")
    func floorSwipeSelectSeeks() async throws {
        let (world, player, controls) = try await openOnTheFloor(at: .seconds(2550))

        controls.pan(.swipeHorizontal(deltaProgress: 0.25))

        #expect(controls.dimsVideo)
        #expect(!controls.state.chromeUp)
        #expect(controls.showsFloorScrubBar)
        #expect(!controls.animatesDiscreteStep)
        #expect(player.virtualFraction == 0.5)
        try await world.until { !world.engine.isPlayingNow }
        #expect(player.desiredPlaying)
        controls.send(.select)
        try await world.until { self.seeks(world) == ["seek(5100.0)"] }
        try await world.until { world.engine.isPlayingNow }
        #expect(controls.state == .floor)
    }

    @Test("a swipe left alone seeks where it points once it has been still for the commit interval")
    func floorSwipeCommitsWhenStill() async throws {
        let (world, _, controls) = try await openOnTheFloor(at: .seconds(2550))

        controls.pan(.swipeHorizontal(deltaProgress: 0.25))
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        #expect(seeks(world).isEmpty)
        world.clock.advance(by: SeekCommitCoalescer.interval)

        try await world.until { self.seeks(world) == ["seek(5100.0)"] }
        #expect(controls.state == .floor)
    }

    @Test("Back during a swipe puts the bar back where the film is, seeks nowhere and lets the picture play")
    func backCancelsASwipe() async throws {
        let (world, player, controls) = try await openOnTheFloor(at: .seconds(2550))
        controls.pan(.swipeHorizontal(deltaProgress: 0.25))
        try await world.until { !world.engine.isPlayingNow }

        controls.send(.menu)

        #expect(controls.state == .floor)
        #expect(player.virtualFraction == 0.25)
        try await world.until { world.engine.isPlayingNow }
        #expect(!world.clock.pendingSleeps.contains(SeekCommitCoalescer.interval))
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.engine.settle()
        #expect(seeks(world).isEmpty)
        #expect(world.app.playback.request != nil)
    }

    @Test("Play/Pause during a swipe seeks there and leaves the film paused")
    func playPauseCommitsASwipePaused() async throws {
        let (world, player, controls) = try await openOnTheFloor(at: .seconds(2550))
        controls.pan(.swipeHorizontal(deltaProgress: 0.25))

        controls.send(.playPause)

        try await world.until { self.seeks(world) == ["seek(5100.0)"] }
        #expect(!player.desiredPlaying)
        try await world.engine.settle()
        #expect(!world.engine.isPlayingNow)
        #expect(controls.state == .floor)
    }

    @Test("a press up during a swipe seeks there and brings up the HUD")
    func pressUpCommitsASwipeIntoTheHUD() async throws {
        let (world, _, controls) = try await openOnTheFloor(at: .seconds(2550))
        controls.pan(.swipeHorizontal(deltaProgress: 0.25))

        controls.send(.click(.up))

        #expect(controls.state == .fullHUD)
        try await world.until { self.seeks(world) == ["seek(5100.0)"] }
    }

    // MARK: - Clicks on the floor

    @Test("two clicks right then Back seek 20 s on at once, in one seek, and leave the player open")
    func backLandsTheClicksAtOnce() async throws {
        let (world, _, controls) = try await openOnTheFloor(at: .seconds(10))
        controls.send(.click(.right))
        controls.send(.click(.right))
        #expect(controls.dimsVideo)

        controls.send(.menu)

        try await world.until { self.seeks(world) == ["seek(30.0)"] }
        #expect(controls.state == .floor)
        try await world.until { () async in !world.clock.pendingSleeps.contains(SeekCommitCoalescer.interval) }
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.engine.settle()
        #expect(seeks(world) == ["seek(30.0)"])
        #expect(world.app.playback.request != nil)
    }

    @Test("a swipe after a click takes over: the click's seek never happens, and the swipe goes on from where the click pointed")
    func aSwipeDropsTheClickSeek() async throws {
        let (world, _, controls) = try await openOnTheFloor(at: .seconds(2550))
        controls.send(.click(.right))

        controls.pan(.swipeHorizontal(deltaProgress: 0.25))
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)

        try await world.until { self.seeks(world) == ["seek(5110.0)"] }
        try await world.engine.settle()
        #expect(seeks(world) == ["seek(5110.0)"])
    }

    @Test("a click seek the engine is slow to land stops dimming the picture 2 s after the click")
    func aSlowClickSeekUndimsAfterTwoSeconds() async throws {
        let clickIdle = Duration.seconds(2)
        let (world, _, controls) = try await openOnTheFloor(at: .seconds(10))
        world.engine.hold(.seek)
        defer { world.engine.release(.seek) }

        controls.send(.click(.right))
        try await world.clock.waitForSleep(dueIn: clickIdle)
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { self.seeks(world) == ["seek(20.0)"] }
        try await world.clock.waitForSleep(dueIn: clickIdle - SeekCommitCoalescer.interval)
        #expect(controls.dimsVideo)
        world.clock.advance(by: clickIdle - SeekCommitCoalescer.interval)

        try await world.until { controls.state == .floor }
        #expect(!controls.dimsVideo)
        #expect(controls.showsFloorScrubBar)
    }

    // MARK: - The HUD's scrubber

    @Test("under the HUD a swipe moves nothing until the scrubber has focus; on it the swipe previews on the HUD's own bar, commits when still, and the next swipe scrubs again")
    func scrubberSwipesKeepTheHUD() async throws {
        let (world, player, controls) = try await openPlaying()
        controls.pan(.swipeHorizontal(deltaProgress: 0.25))
        #expect(controls.state == .fullHUD)
        #expect(player.flight == nil)

        controls.scrubberFocusChanged(true)
        controls.pan(.swipeHorizontal(deltaProgress: 0.25))

        #expect(controls.state.chromeUp)
        #expect(!controls.showsFloorScrubBar)
        #expect(!controls.animatesDiscreteStep)
        controls.pan(.swipeVertical)
        #expect(controls.state.chromeUp && controls.state != .fullHUD)
        try await world.until { !world.engine.isPlayingNow }
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { self.seeks(world) == ["seek(2560.0)"] }
        #expect(controls.state == .fullHUD)

        controls.pan(.swipeHorizontal(deltaProgress: 0.25))
        #expect(controls.state.chromeUp && controls.state != .fullHUD)
    }

    @Test("steps on the HUD's scrubber add up to one seek, which Select lands at once with the HUD kept up")
    func scrubberStepsLandOnSelect() async throws {
        let (world, _, controls) = try await openPlaying()
        controls.scrubberFocusChanged(true)
        controls.step(.right)
        controls.step(.right)
        #expect(controls.animatesDiscreteStep)

        controls.send(.select)

        try await world.until { self.seeks(world) == ["seek(30.0)"] }
        #expect(controls.state == .fullHUD)
        try await world.until { () async in !world.clock.pendingSleeps.contains(SeekCommitCoalescer.interval) }
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.engine.settle()
        #expect(seeks(world) == ["seek(30.0)"])
    }

    @Test("Back after a step on the HUD's scrubber folds the HUD and lands the step at once")
    func backLandsAScrubberStep() async throws {
        let (world, _, controls) = try await openPlaying()
        controls.scrubberFocusChanged(true)
        controls.step(.left)

        controls.back()

        #expect(controls.state == .floor)
        #expect(!controls.dimsVideo)
        try await world.until { self.seeks(world) == ["seek(0.0)"] }
    }

    @Test("a step on the HUD's scrubber keeps the HUD up until its seek lands, and the HUD folds 4 s after")
    func aLandingSeekKeepsTheHUDUp() async throws {
        let (world, player, controls) = try await openPlaying()
        world.engine.landsSeeks = false
        controls.scrubberFocusChanged(true)
        controls.step(.right)
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { self.seeks(world) == ["seek(20.0)"] }

        world.clock.advance(by: Self.idle)
        await letTimersRun()
        #expect(controls.state == .fullHUD)

        try await world.streamPlays(at: .seconds(20), of: Self.runtime)
        try await world.until { player.flight == nil }
        try await world.clock.waitForSleep(dueIn: Self.idle)
        world.clock.advance(by: Self.idle)
        try await world.until { controls.state == .floor }
    }

    @Test("paused, the HUD stays up; playing again folds it 4 s later")
    func pauseKeepsTheHUDUp() async throws {
        let (world, player, controls) = try await openPlaying()

        controls.togglePlayPause()
        try await world.until { !player.desiredPlaying }
        controls.noteActivity()
        await letTimersRun()
        world.clock.advance(by: Self.idle)
        await letTimersRun()
        #expect(controls.state == .fullHUD)

        controls.togglePlayPause()
        try await world.clock.waitForSleep(dueIn: Self.idle)
        world.clock.advance(by: Self.idle)
        try await world.until { controls.state == .floor }
    }

    @Test("folding the HUD closes the debug sheet and forgets the scrubber's focus, so summoned again a swipe scrubs nothing until the scrubber has focus")
    func foldForgetsWhatWasOpen() async throws {
        let (world, player, controls) = try await openPlaying()
        controls.scrubberFocusChanged(true)
        controls.debugSheetChanged(open: true)
        controls.debugSheetChanged(open: false)
        controls.debugSheetChanged(open: true)

        controls.back()

        #expect(controls.state == .floor)
        #expect(!controls.interaction.debugOpen)
        controls.pan(.swipeVertical)
        #expect(controls.state == .fullHUD)
        controls.pan(.swipeHorizontal(deltaProgress: 0.25))
        #expect(controls.state == .fullHUD)
        #expect(player.flight == nil)
        await world.closePlayer()
    }

    // MARK: - Before and between streams

    @Test("before the film has started, Select, Play/Pause, a swipe and clicks do nothing, and the HUD stays over the load")
    func nothingSeeksBeforeTheFilmStarts() async throws {
        let (world, player, controls) = try await openHeat()
        try await world.until { controls.state == .fullHUD }

        controls.send(.select)
        controls.send(.playPause)
        controls.send(.click(.left))
        controls.send(.swipeHorizontal(deltaProgress: 0.25))
        controls.send(.click(.down))
        try await world.engine.settle()

        #expect(controls.state == .fullHUD)
        #expect(player.flight == nil)
        #expect(!world.engine.calls.contains("pause"))
        #expect(seeks(world).isEmpty)
    }

    /// `episode` of Severance's three playing at `position` on the clean floor.
    private func openSeverance(
        _ episode: String = "Severance S1E1", at position: Duration
    ) async throws -> (AppWorld, PlayerViewModel, PlayerRemoteControls) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play(episode, on: den)
        let player = try await world.openPlayer()
        let controls = world.remoteControls(for: player)
        try await world.until { player.nextEpisode != nil }
        try await world.streamPlays(at: position, of: Self.episodeLength)
        try await world.until { controls.state == .floor }
        return (world, player, controls)
    }

    private static let episodeLength = Duration.seconds(3000)

    @Test("the HUD kept up through the next episode's load is still up when it plays, and Back while it loads folds the HUD instead of closing the player")
    func theHUDOutlivesAnEpisodeLoad() async throws {
        let (world, player, controls) = try await openSeverance(at: .seconds(600))
        controls.send(.click(.up))

        controls.playNext()
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }
        try await world.streamPlays(at: .zero, of: Self.episodeLength)
        try await world.until { player.acceptsPlaybackCommands }
        #expect(controls.state == .fullHUD)

        try await world.until { player.nextEpisode?.name == "Severance S1E3" }
        controls.playNext()
        try await world.until { !player.acceptsPlaybackCommands }
        controls.back()
        #expect(controls.state == .floor)
        #expect(world.app.playback.request != nil)
    }

    @Test("Previous Episode drops a scrubber step still waiting to seek, and plays the episode before from its start")
    func previousEpisodeDropsThePendingStep() async throws {
        let (world, player, controls) = try await openSeverance("Severance S1E2", at: .seconds(600))
        controls.send(.click(.up))
        controls.scrubberFocusChanged(true)
        controls.step(.right)
        try #require(player.pendingSeekTarget != nil)

        controls.playPrevious()

        #expect(player.pendingSeekTarget == nil)
        try await world.until {
            player.title == "1. Severance S1E1" && world.engines.count == 2 && world.engine.calls.contains("play")
        }
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.streamPlays(at: .zero, of: Self.episodeLength)
        #expect(!world.engines.engines.contains { $0.calls.contains { $0.hasPrefix("seek(") } })
    }

    enum Gesture: CaseIterable, Sendable { case floorSwipe, scrubberSwipe, click }

    @Test("an episode that ends under a scrub folds it back where it began, and nothing it held seeks the next episode or keeps it paused",
          arguments: Gesture.allCases)
    func anEpisodeEndFoldsTheScrub(_ gesture: Gesture) async throws {
        let (world, player, controls) = try await openSeverance(at: .seconds(2990))
        switch gesture {
        case .floorSwipe:
            controls.pan(.swipeHorizontal(deltaProgress: -0.5))
        case .scrubberSwipe:
            controls.send(.click(.up))
            controls.scrubberFocusChanged(true)
            controls.pan(.swipeHorizontal(deltaProgress: -0.5))
        case .click:
            controls.send(.click(.left))
        }
        let first = world.engine

        world.streamEnds()
        try await world.until { !player.acceptsPlaybackCommands }
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }

        #expect(controls.state == (gesture == .scrubberSwipe ? .fullHUD : .floor))
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.streamPlays(at: .zero, of: Self.episodeLength)
        #expect(controls.state == (gesture == .scrubberSwipe ? .fullHUD : .floor))
        #expect(!first.calls.contains { $0.hasPrefix("seek(") })
        #expect(seeks(world).isEmpty)
        #expect(world.engine.isPlayingNow)
    }

    @Test("after the stream fails, Try Again's load starts on the clean floor with nothing open, and Back on a HUD summoned over it folds the HUD")
    func tryAgainStartsOnTheFloor() async throws {
        let (world, player, controls) = try await openPlaying()
        controls.debugSheetChanged(open: true)

        world.streamFailsToDecode()
        try await world.until { if case .failed = player.phase { true } else { false } }
        let retrying = Task { await player.retry() }
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }

        try await world.until { controls.state == .floor }
        #expect(!controls.interaction.debugOpen)
        controls.send(.click(.up))
        controls.back()
        #expect(controls.state == .floor)
        #expect(world.app.playback.request != nil)
        try await world.streamPlays(at: .seconds(10), of: Self.runtime)
        await retrying.value
    }

    @Test("after a stream that fails before a seek lands, Try Again's film plays on a floor with no bar left over it")
    func failedSeekLeavesNoBar() async throws {
        let (world, player, controls) = try await openOnTheFloor(at: .seconds(10))
        world.engine.hold(.seek)
        controls.send(.click(.right))
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { self.seeks(world) == ["seek(20.0)"] && controls.landingLingers }
        let failed = world.engine
        world.streamFailsToDecode()
        try await world.until { if case .failed = player.phase { true } else { false } }
        failed.release(.seek)

        await player.retry()
        try await world.streamPlays(at: .seconds(10), of: Self.runtime)

        try await world.until { controls.state == .floor }
        #expect(!controls.showsFloorScrubBar)
    }

    // MARK: - The segment button

    /// Heat 30 s in, inside its intro, with the Skip button over the clean floor.
    private func openInTheIntro() async throws -> (AppWorld, PlayerViewModel, PlayerRemoteControls) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170).intro(of: "Heat", from: 0, to: 90)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        let controls = world.remoteControls(for: player)
        try await world.streamPlays(at: .seconds(30), of: Self.runtime)
        try await world.until { controls.state == .floor }
        try await world.until { player.segmentPromptGate.promptVisible(enabled: controls.segmentPromptEnabled) }
        return (world, player, controls)
    }

    @Test("while the Skip button shows, Select skips the intro instead of pausing")
    func selectPressesTheSkipButton() async throws {
        let (world, player, controls) = try await openInTheIntro()

        controls.send(.select)

        try await world.until { self.seeks(world) == ["seek(90.0)"] }
        #expect(player.desiredPlaying)
        #expect(controls.state == .floor)
    }

    @Test("while the Skip button shows, a press down brings up the HUD and puts the button away for this intro")
    func aRevealSpendsTheSkipButton() async throws {
        let (world, player, controls) = try await openInTheIntro()

        controls.send(.click(.down))

        #expect(controls.state == .fullHUD)
        controls.back()
        #expect(!player.segmentPromptGate.promptVisible(enabled: controls.segmentPromptEnabled))
        controls.send(.select)
        try await world.until { !player.desiredPlaying }
        #expect(seeks(world).isEmpty)
    }

    @Test("while the Skip button shows, Back still closes the player and a swipe still scrubs")
    func backAndSwipesPassTheSkipButton() async throws {
        let (world, _, controls) = try await openInTheIntro()

        controls.pan(.swipeHorizontal(deltaProgress: 0.25))
        #expect(controls.state == .swipeScrub(chrome: false))
        controls.send(.menu)
        controls.send(.menu)

        #expect(world.app.playback.request == nil)
    }

    // MARK: - The shelf

    @Test("Back with the shelf open closes it, focus on the tab that opened it, and leaves the HUD up")
    func backClosesTheShelf() async throws {
        let (world, _, controls) = try await openPlaying()
        controls.open(.speed)
        controls.choose(.chapters)
        #expect(controls.interaction.panel == nil)
        #expect(controls.shelfOwnsScreen)

        controls.back()
        #expect(!controls.shelfOwnsScreen)
        #expect(controls.state == .fullHUD)
        #expect(world.app.playback.request != nil)

        controls.back()
        #expect(controls.state == .floor)
        try await world.closesPlayer()
    }

    @Test("choosing the open shelf's own tab closes it, and the HUD it kept up folds 4 s later")
    func openTabClosesTheShelf() async throws {
        let (world, _, controls) = try await openPlaying()
        controls.choose(.chapters)
        await letTimersRun()
        world.clock.advance(by: Self.idle)
        await letTimersRun()
        #expect(controls.state == .fullHUD)

        controls.choose(.chapters)
        #expect(!controls.shelfOwnsScreen)
        try await world.clock.waitForSleep(dueIn: Self.idle)
        world.clock.advance(by: .seconds(3))
        await letTimersRun()
        #expect(controls.state == .fullHUD)
        world.clock.advance(by: .seconds(1))
        try await world.until { controls.state == .floor }
        try await world.closesPlayer()
    }

    @Test("while the HUD's scrubber previews a swipe or a click step, everything but the bar hides and takes no focus and the picture dims, and the HUD returns when the seek lands or is cancelled")
    func hudScrubLeavesTheBarAlone() async throws {
        let (world, player, controls) = try await openPlaying()
        controls.scrubberFocusChanged(true)
        #expect(!controls.barOwnsScreen)
        #expect(!controls.dimsVideo)

        controls.pan(.swipeHorizontal(deltaProgress: 0.1))
        #expect(controls.barOwnsScreen)
        #expect(controls.dimsVideo)
        controls.send(.select)
        try await world.until { player.flight == nil }
        #expect(!controls.barOwnsScreen)
        #expect(!controls.dimsVideo)
        #expect(controls.state == .fullHUD)

        controls.step(.right)
        #expect(controls.barOwnsScreen)
        #expect(controls.dimsVideo)
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { player.flight == nil }
        #expect(!controls.barOwnsScreen)

        controls.pan(.swipeHorizontal(deltaProgress: 0.1))
        #expect(controls.barOwnsScreen)
        controls.back()
        #expect(!controls.barOwnsScreen)
        #expect(!controls.dimsVideo)
        #expect(controls.state == .fullHUD)
        await world.closePlayer()
    }

    @Test("redundant remote HUD focus and swipe-delta calls do not trigger spurious observation notifications")
    func redundantRemoteHUDCallsStayObservationSilent() async throws {
        let (world, _, controls) = try await openPlaying()
        controls.scrubberFocusChanged(true)
        controls.pan(.swipeHorizontal(deltaProgress: 0.05))
        #expect(controls.barOwnsScreen)

        let hudNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = controls.state
            _ = controls.barOwnsScreen
            _ = controls.dimsVideo
        } onChange: {
            hudNotified.withLock { $0 = true }
        }
        // Repeated focus=true and additional swipe deltas keep PlayerTVHUD unchanged.
        controls.scrubberFocusChanged(true)
        controls.pan(.swipeHorizontal(deltaProgress: 0.05))
        #expect(!hudNotified.withLock { $0 })

        // Cancelling the scrub returns to .fullHUD and must notify observers.
        controls.back()
        #expect(hudNotified.withLock { $0 })
        #expect(controls.state == .fullHUD)
        await world.closePlayer()
    }
}
