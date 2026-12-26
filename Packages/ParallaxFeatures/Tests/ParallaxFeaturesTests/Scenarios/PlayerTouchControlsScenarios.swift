import CoreMedia
import Foundation
import Observation
import os
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import Testing

/// The touch player's chrome over a playing film: when it hides by itself, what a tap and a
/// double-tap do, and how long the double-tap's seek affordance stays.
@MainActor
@Suite("Touch player controls", .timeLimit(.minutes(1)))
struct PlayerTouchControlsScenarios {
    private static let runtime = Duration.seconds(10200)
    private static let hideDelay = Duration.seconds(3)
    private static let surface = CGSize(width: 900, height: 400)
    private static let rightThird = CGPoint(x: 800, y: 200)
    private static let middle = CGPoint(x: 450, y: 200)

    private func openHeat() async throws -> (AppWorld, PlayerViewModel, PlayerTouchControls) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .chapters(of: "Heat", [("Opening", 0), ("Heist", 3600)])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10), of: Self.runtime)
        let controls = world.touchControls(for: player)
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        return (world, player, controls)
    }

    @Test("the controls hide 3 s after the last touch while the film plays, and the status bar and home indicator go with them")
    func controlsHideThreeSecondsAfterTheLastTouch() async throws {
        let (world, _, controls) = try await openHeat()
        world.clock.advance(by: .seconds(2))

        controls.reveal()
        try await world.clock.waitForSleep(dueIn: .seconds(3))
        world.clock.advance(by: .seconds(2))
        await letTimersRun()

        #expect(world.clock.pendingSleeps.contains(.seconds(1)))
        #expect(controls.visible)
        world.clock.advance(by: .seconds(1))
        try await world.until { !controls.visible }
        #expect(controls.statusBarHidden)
        #expect(!controls.systemOverlaysVisible)
    }

    @Test("a tap in the middle of the picture toggles the controls, and showing them starts the 3 s again")
    func tapTogglesTheControls() async throws {
        let (world, _, controls) = try await openHeat()
        world.clock.advance(by: .seconds(2))

        controls.tap(at: Self.middle, in: Self.surface)
        #expect(!controls.visible)

        controls.tap(at: Self.middle, in: Self.surface)
        #expect(controls.visible)
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: .seconds(1))
        await letTimersRun()
        #expect(controls.visible)
        world.clock.advance(by: .seconds(2))
        try await world.until { !controls.visible }
    }

    @Test("paused, the controls stay up, touched or not; playing again starts the 3 s")
    func pauseKeepsTheControlsUp() async throws {
        let (world, player, controls) = try await openHeat()

        controls.togglePlayPause()
        try await world.until { !player.desiredPlaying }
        controls.reveal()
        await letTimersRun()
        world.clock.advance(by: Self.hideDelay)
        await letTimersRun()

        #expect(controls.visible)
        controls.togglePlayPause()
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: Self.hideDelay)
        try await world.until { !controls.visible }
    }

    @Test("an open menu keeps the controls up; closing it starts the 3 s again")
    func openMenuKeepsTheControlsUp() async throws {
        let (world, _, controls) = try await openHeat()

        controls.open(.speed)

        #expect(controls.interaction.panel?.kind == .speed)
        #expect(!world.clock.pendingSleeps.contains(Self.hideDelay))
        #expect(!controls.pullToDismissEnabled)
        controls.closeMenu()
        #expect(controls.interaction.panel == nil)
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: Self.hideDelay)
        try await world.until { !controls.visible }
    }

    @Test("a double-tap on the right third hides the controls, seeks 10 s on once the taps settle, and its affordance stays 0.9 s after the last tap")
    func doubleTapSeeksAndItsBurstEnds() async throws {
        let (world, _, controls) = try await openHeat()

        controls.tap(at: Self.rightThird, in: Self.surface)
        controls.tap(at: Self.rightThird, in: Self.surface)

        #expect(!controls.visible)
        let burst = try #require(controls.shownBurst)
        #expect(burst.direction == .forward)
        #expect(burst.tapPoint == Self.rightThird)
        #expect(burst.label == "10 seconds")
        #expect(burst.accessibilityLabel == "Skipped forward 10 seconds")
        try await world.clock.waitForSleep(dueIn: PlayerTouchChrome.burstDuration)
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { world.engine.calls.contains("seek(20.0)") }

        try await world.clock.waitForSleep(dueIn: PlayerTouchChrome.burstDuration - SeekCommitCoalescer.interval)
        world.clock.advance(by: PlayerTouchChrome.burstDuration - SeekCommitCoalescer.interval)
        try await world.until { controls.shownBurst == nil }
    }

    @Test("a chapter picked while a double-tap's seek waits drops that seek, so playback stays at the chapter")
    func chapterPickDropsTheBurstSeek() async throws {
        let (world, player, controls) = try await openHeat()
        controls.tap(at: Self.rightThird, in: Self.surface)
        controls.tap(at: Self.rightThird, in: Self.surface)

        controls.seek(to: try #require(player.chapterCards.last))
        try await world.until { world.engine.calls.contains("seek(3600.0)") }
        try await world.until { () async in !world.clock.pendingSleeps.contains(SeekCommitCoalescer.interval) }
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.engine.settle()

        #expect(!world.engine.calls.contains("seek(20.0)"))
        #expect(controls.shownBurst == nil)
    }

    @Test("a finger on the scrub bar collapses the chrome to the lone bar and holds the pull and the segment button off; lifting it seeks there once")
    func dragScrubSeeksOnce() async throws {
        let (world, player, controls) = try await openHeat()

        controls.scrubDragged(to: 0.25)
        controls.scrubDragged(to: 0.5)

        try await world.until { !world.engine.isPlayingNow }
        #expect(player.desiredPlaying)
        #expect(controls.dragScrubbing)
        #expect(controls.statusBarHidden)
        #expect(!controls.pullToDismissEnabled)
        #expect(!controls.segmentPromptEnabled)
        controls.scrubEnded(at: 0.5)
        try await world.until { world.engine.calls.contains("seek(5100.0)") }
        #expect(world.engine.calls.filter { $0.hasPrefix("seek(") } == ["seek(5100.0)"])
        #expect(!controls.dragScrubbing)
    }

    /// Lets a timer just armed park on the clock, or one the clock just woke run its body.
    private func letTimersRun() async {
        for _ in 0..<20 { await Task.yield() }
    }

    // MARK: - Taps on the picture

    private static let leftThird = CGPoint(x: 100, y: 200)

    private func tap(_ controls: PlayerTouchControls, _ point: CGPoint, after gap: Duration = .zero, in world: AppWorld) {
        world.clock.advance(by: gap)
        controls.tap(at: point, in: Self.surface)
    }

    @Test("a lone tap on a side hides the controls at once and a slow second tap shows them; a quick pair there hides them and seeks 10 s back")
    func sideTapsToggleUntilTheyPair() async throws {
        let (world, _, controls) = try await openHeat()

        tap(controls, Self.leftThird, in: world)
        #expect(!controls.visible)
        tap(controls, Self.leftThird, after: .milliseconds(310), in: world)
        #expect(controls.visible)
        #expect(controls.shownBurst == nil)

        tap(controls, Self.leftThird, after: .milliseconds(290), in: world)

        #expect(!controls.visible)
        let burst = try #require(controls.shownBurst)
        #expect(burst.label == "10 seconds")
        #expect(burst.accessibilityLabel == "Skipped back 10 seconds")
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { world.engine.calls.contains("seek(0.0)") }
    }

    @Test("a tap in the middle never pairs with the side tap after it")
    func aMiddleTapNeverPairs() async throws {
        let (world, _, controls) = try await openHeat()

        tap(controls, Self.middle, in: world)
        tap(controls, Self.rightThird, after: .milliseconds(100), in: world)

        #expect(controls.visible)
        #expect(controls.shownBurst == nil)
    }

    @Test("taps on one side add 10 s each to the burst on the same clock, each restarting its fade, a middle tap leaves it alone, and the other side starts a new burst back where it was tapped; one seek lands the sum")
    func theBurstAddsUpAndReverses() async throws {
        let (world, _, controls) = try await openHeat()
        tap(controls, Self.rightThird, in: world)
        tap(controls, Self.rightThird, after: .milliseconds(100), in: world)
        let first = try #require(controls.shownBurst)

        tap(controls, Self.rightThird, after: .milliseconds(200), in: world)
        let extended = try #require(controls.shownBurst)
        #expect(extended.label == "20 seconds")
        #expect(extended.burstStart == first.burstStart)
        #expect(abs(extended.lastTap.timeIntervalSince(first.lastTap) - 0.2) < 1e-6)
        #expect(extended.trigger == first.trigger + 1)

        tap(controls, Self.middle, after: .milliseconds(100), in: world)
        #expect(controls.shownBurst == extended)
        #expect(!controls.visible)

        tap(controls, Self.leftThird, after: .milliseconds(100), in: world)
        let reversed = try #require(controls.shownBurst)
        #expect(reversed.direction == .backward)
        #expect(reversed.tapPoint == Self.leftThird)
        #expect(reversed.label == "10 seconds")
        #expect(reversed.burstStart > extended.burstStart)
        #expect(reversed.trigger == extended.trigger + 1)

        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { world.engine.calls.contains("seek(20.0)") }
        #expect(world.engine.calls.filter { $0.hasPrefix("seek(") } == ["seek(20.0)"])
    }

    @Test("before the film plays, a double-tap on a side only toggles the controls, and VoiceOver's adjust on the bar seeks nothing")
    func aDoubleTapBeforePlaybackToggles() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        let controls = world.touchControls(for: player)

        tap(controls, Self.rightThird, in: world)
        tap(controls, Self.rightThird, after: .milliseconds(100), in: world)

        #expect(controls.visible)
        #expect(controls.shownBurst == nil)
        #expect(player.pendingSeekTarget == nil)
        controls.adjustScrubBar(.forward)
        #expect(player.pendingSeekTarget == nil)
    }

    @Test("VoiceOver's adjust on the bar under a double-tap's burst brings the controls back, takes the burst down for good, and seeks 10 s on from where the burst pointed")
    func voiceOverAdjustStepsFromTheBurst() async throws {
        let (world, _, controls) = try await openHeat()
        tap(controls, Self.rightThird, in: world)
        tap(controls, Self.rightThird, after: .milliseconds(100), in: world)
        _ = try #require(controls.shownBurst)

        controls.adjustScrubBar(.forward)

        #expect(controls.visible)
        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { world.engine.calls.contains("seek(30.0)") }
        #expect(world.engine.calls.filter { $0.hasPrefix("seek(") } == ["seek(30.0)"])
        tap(controls, Self.middle, after: .milliseconds(400), in: world)
        #expect(!controls.visible)
        #expect(controls.shownBurst == nil)
    }

    @Test("each panel tells VoiceOver which menu it is")
    func eachPanelIsNamedForVoiceOver() async throws {
        let (world, _, controls) = try await openHeat()

        for (kind, name) in [(PlayerTrackMenuKind.audio, "Audio"), (.subtitles, "Subtitles"),
                             (.speed, "Playback speed")] {
            controls.open(kind)
            #expect(controls.interaction.panel?.kind.accessibilityTitle == name)
        }
        await world.closePlayer()
    }

    @Test("Picture in Picture from the top bar hands the picture to the system and starts the controls' 3 s again")
    func pictureInPictureStartsTheHideAgain() async throws {
        let (world, player, controls) = try await openHeat()
        var started = 0
        player.startPiPAction = { started += 1 }
        world.clock.advance(by: .seconds(2))

        controls.startPiP()

        #expect(started == 1)
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: .seconds(2))
        await letTimersRun()
        #expect(controls.visible)
        world.clock.advance(by: .seconds(1))
        try await world.until { !controls.visible }
    }

    @Test("a tap with a menu open closes it and keeps the controls up, hiding 3 s later")
    func aTapClosesTheMenu() async throws {
        let (world, _, controls) = try await openHeat()
        controls.open(.speed)

        tap(controls, Self.middle, in: world)

        #expect(controls.interaction.panel == nil)
        #expect(controls.visible)
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: Self.hideDelay)
        try await world.until { !controls.visible }
    }

    // MARK: - What holds the controls up

    @Test("a hide that runs out just as a menu opens or a finger takes the bar leaves the controls up", arguments: [false, true])
    func aHideThatLosesTheRaceDoesNothing(fingerOnTheBar: Bool) async throws {
        let (world, _, controls) = try await openHeat()

        world.clock.advance(by: Self.hideDelay)
        if fingerOnTheBar { controls.scrubDragged(to: 0.25) } else { controls.open(.audio) }
        await letTimersRun()

        #expect(controls.visible)
        #expect(controls.interaction.panel?.kind == (fingerOnTheBar ? nil : .audio))
    }

    @Test("a finger on the bar keeps the controls up past the 3 s, and a second finger's tap doesn't hide them")
    func aFingerOnTheBarHoldsTheControls() async throws {
        let (world, _, controls) = try await openHeat()

        controls.scrubDragged(to: 0.25)
        world.clock.advance(by: Self.hideDelay)
        await letTimersRun()
        tap(controls, Self.middle, in: world)

        #expect(controls.visible)
        #expect(controls.dragScrubbing)
        #expect(!world.clock.pendingSleeps.contains(Self.hideDelay))
    }

    @Test("the film resuming from the lock screen during a pull-to-dismiss drag still holds the controls up")
    func aPullHoldsTheControlsThroughAResume() async throws {
        let (world, player, controls) = try await openHeat()
        controls.togglePlayPause()
        try await world.until { !player.desiredPlaying }

        controls.pullDragChanged(true)
        world.nowPlaying.onPlay?()
        try await world.until { player.desiredPlaying }
        world.clock.advance(by: Self.hideDelay)
        await letTimersRun()

        #expect(controls.visible)
    }

    @Test("a second report that the debug sheet closed does not start the 3 s over")
    func aRepeatedSheetCloseKeepsTheHide() async throws {
        let (world, _, controls) = try await openHeat()
        controls.debugSheetChanged(open: true)
        controls.debugSheetChanged(open: false)
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: .seconds(2))

        controls.debugSheetChanged(open: false)
        world.clock.advance(by: .seconds(1))

        try await world.until { !controls.visible }
    }

    @Test("a pull-to-dismiss drag holds the controls up, and letting go starts the 3 s again")
    func aPullHoldsTheControls() async throws {
        let (world, _, controls) = try await openHeat()

        controls.pullDragChanged(true)
        #expect(!world.clock.pendingSleeps.contains(Self.hideDelay))
        world.clock.advance(by: Self.hideDelay)
        #expect(controls.visible)

        controls.pullDragChanged(false)
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: Self.hideDelay)
        try await world.until { !controls.visible }
    }

    @Test("the debug sheet holds the controls up like a menu; with both open, closing the menu still holds them, and closing the sheet starts the 3 s")
    func theDebugSheetHoldsTheControls() async throws {
        let (world, _, controls) = try await openHeat()

        controls.debugSheetChanged(open: true)
        #expect(!world.clock.pendingSleeps.contains(Self.hideDelay))
        #expect(!controls.pullToDismissEnabled)
        controls.open(.speed)
        controls.closeMenu()
        await letTimersRun()
        world.clock.advance(by: Self.hideDelay)
        await letTimersRun()
        #expect(controls.visible)

        controls.debugSheetChanged(open: false)
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: Self.hideDelay)
        try await world.until { !controls.visible }
    }

    // MARK: - The drag-scrub's commit

    @Test("a seek a slow engine is still making for one drag doesn't end the next drag's scrub, and the centre transport stays out until the last one lands")
    func aSlowCommitLeavesTheNextDragAlone() async throws {
        let (world, _, controls) = try await openHeat()
        world.engine.hold(.seek)
        controls.scrubDragged(to: 0.25)
        controls.scrubEnded(at: 0.25)
        try await world.until({ () async in world.engine.hasParked(.seek) })
        #expect(!controls.dragScrubbing)
        #expect(controls.chrome.scrubInFlight)
        #expect(!controls.showsTransport)

        controls.scrubDragged(to: 0.5)
        world.engine.release(.seek)
        try await world.engine.settle()
        await letTimersRun()

        #expect(controls.dragScrubbing)
        controls.scrubEnded(at: 0.5)
        try await world.until { world.engine.calls.contains("seek(5100.0)") }
        try await world.until { controls.showsTransport }
        #expect(!controls.chrome.scrubInFlight)
        #expect(!controls.dragScrubbing)
    }

    // MARK: - When the stream changes under the controls

    @Test("a failure brings back the status bar and home indicator and frees pull-to-dismiss over the error scrim, and Try Again comes back with the controls up, hiding 3 s later")
    func aFailureStartsTheControlsOver() async throws {
        let (world, player, controls) = try await openHeat()
        controls.open(.audio)
        controls.scrubDragged(to: 0.25)

        world.streamFailsToDecode()
        try await world.until { if case .failed = player.phase { true } else { false } }

        #expect(controls.visible)
        #expect(!controls.statusBarHidden)
        #expect(controls.systemOverlaysVisible)
        #expect(controls.pullToDismissEnabled)
        #expect(controls.interaction.panel == nil)

        let retrying = Task { await player.retry() }
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }
        try await world.streamPlays(at: .seconds(10), of: Self.runtime)
        await retrying.value
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        world.clock.advance(by: Self.hideDelay)
        try await world.until { !controls.visible }
    }

    private static let episodeLength = Duration.seconds(3000)

    /// `episode` of Severance's `count` playing at `position`, its controls up.
    private func openSeverance(
        _ episode: String = "Severance S1E1", of count: Int = 2, at position: Duration
    ) async throws -> (AppWorld, PlayerViewModel, PlayerTouchControls) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [count])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play(episode, on: den)
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode != nil }
        try await world.streamPlays(at: position, of: Self.episodeLength)
        let controls = world.touchControls(for: player)
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)
        return (world, player, controls)
    }

    enum Jump: CaseIterable, Sendable { case previous, next }

    @Test("Previous or Next Episode under a double-tap's burst drops the burst's seek, brings the controls back, and plays that episode from its start",
          arguments: Jump.allCases)
    func anEpisodeJumpDropsTheBurst(_ jump: Jump) async throws {
        let (world, player, controls) = try await openSeverance("Severance S1E2", of: 3, at: .seconds(600))
        tap(controls, Self.rightThird, in: world)
        tap(controls, Self.rightThird, after: .milliseconds(100), in: world)
        try #require(player.pendingSeekTarget != nil)

        switch jump {
        case .previous: controls.playPrevious()
        case .next: controls.playNext()
        }

        #expect(controls.visible)
        #expect(player.pendingSeekTarget == nil)
        let title = jump == .previous ? "1. Severance S1E1" : "3. Severance S1E3"
        try await world.until { player.title == title && world.engines.count == 2 && world.engine.calls.contains("play") }
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.streamPlays(at: .zero, of: Self.episodeLength)
        #expect(!world.engines.engines.contains { $0.calls.contains { $0.hasPrefix("seek(") } })
    }

    @Test("an episode that ends with a menu open and a finger on the bar keeps both over the next one's load; lifting the finger then seeks nothing and hands the bar back")
    func anEpisodeEndKeepsTheMenuAndTheDrag() async throws {
        let (world, _, controls) = try await openSeverance(at: .seconds(2990))
        controls.open(.speed)
        controls.scrubDragged(to: 0.25)

        world.streamEnds()
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }

        #expect(controls.visible)
        #expect(controls.dragScrubbing)
        #expect(controls.interaction.panel?.kind == .speed)
        #expect(!controls.pullToDismissEnabled)
        controls.scrubEnded(at: 0.25)
        #expect(!controls.dragScrubbing)
        #expect(controls.visible)
        try await world.streamPlays(at: .zero, of: Self.episodeLength)
        #expect(!world.engines.engines.contains { $0.calls.contains { $0.hasPrefix("seek(") } })
    }

    @Test("an episode that ends under a double-tap's burst brings the controls back over the next one's load, and hiding them then shows no burst")
    func anEpisodeEndDropsTheBurst() async throws {
        let (world, _, controls) = try await openSeverance(at: .seconds(2990))
        tap(controls, Self.leftThird, in: world)
        tap(controls, Self.leftThird, after: .milliseconds(100), in: world)
        _ = try #require(controls.shownBurst)

        world.streamEnds()
        try await world.until { controls.visible }
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }
        try await world.streamPlays(at: .zero, of: Self.episodeLength)

        tap(controls, Self.middle, after: .milliseconds(400), in: world)
        #expect(!controls.visible)
        #expect(controls.shownBurst == nil)
    }

    @Test("a picture subtitle picked under a double-tap's burst reloads the stream, and a tap then hides the controls without bringing the burst back")
    func aReloadDropsTheBurst() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese")],
                     subtitles: [FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .image, isEmbedded: true)])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        let controls = world.touchControls(for: player)
        tap(controls, Self.rightThird, in: world)
        tap(controls, Self.rightThird, after: .milliseconds(100), in: world)
        _ = try #require(controls.shownBurst)

        den.holdResponses(to: .playbackInfo)
        controls.pick(try #require(player.menu(.subtitles).rows.first { $0.title == "English" }))
        try await world.until { player.isMidSessionReload }
        tap(controls, Self.rightThird, after: .milliseconds(350), in: world)

        #expect(!controls.visible)
        #expect(controls.shownBurst == nil)
        den.releaseResponses()
    }

    @Test("picking an episode from the shelf under a double-tap's burst drops the burst's seek and plays that episode from its start")
    func aShelfPickDropsTheBurst() async throws {
        let (world, player, controls) = try await openSeverance("Severance S1E2", of: 3, at: .seconds(600))
        controls.choose(.episodes)
        try await world.until {
            if case .loaded(let episodes) = player.seasonShelf?.episodes { episodes.count == 3 } else { false }
        }
        guard case .loaded(let episodes) = player.seasonShelf?.episodes, let target = episodes.last else {
            Issue.record("expected loaded episodes on the shelf")
            return
        }
        controls.closeShelf()
        tap(controls, Self.rightThird, in: world)
        tap(controls, Self.rightThird, after: .milliseconds(100), in: world)
        try #require(player.pendingSeekTarget != nil)

        controls.play(.episode(target))

        #expect(player.pendingSeekTarget == nil)
        try await world.until { player.title == "3. Severance S1E3" && world.engines.count == 2 && world.engine.calls.contains("play") }
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.streamPlays(at: .zero, of: Self.episodeLength)
        #expect(!world.engines.engines.contains { $0.calls.contains { $0.hasPrefix("seek(") } })
    }

    @Test("no-op touch chrome calls do not trigger spurious observation notifications")
    func noOpChromeCallsStayObservationSilent() async throws {
        let (world, _, controls) = try await openHeat()

        let chromeNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = controls.visible
            _ = controls.interaction
        } onChange: {
            chromeNotified.withLock { $0 = true }
        }
        // Already visible, no burst, pull already false — chrome struct is unchanged.
        controls.reveal()
        controls.pullDragChanged(false)
        #expect(!chromeNotified.withLock { $0 })

        // A real change (opening a menu) must still notify observers.
        controls.open(.audio)
        #expect(chromeNotified.withLock { $0 })
        controls.closeMenu()
        try await world.clock.waitForSleep(dueIn: Self.hideDelay)

        // Manual hide leaves the existing auto-hide timer armed; when it later fires on an
        // already-hidden chrome, it must stay observation-silent.
        tap(controls, Self.middle, in: world)
        #expect(!controls.visible)
        let hideNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = controls.visible
            _ = controls.interaction
        } onChange: {
            hideNotified.withLock { $0 = true }
        }
        world.clock.advance(by: Self.hideDelay)
        await letTimersRun()
        #expect(!hideNotified.withLock { $0 })
        await world.closePlayer()
    }
}
