import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// Heat by direct play, ten minutes into its 170. The engine lands a seek only when the scenario
/// pushes the beat that lands it.
@MainActor
struct HeatAtTenMinutes {
    nonisolated static let runtime = CMTime.seconds(10200)

    let den: FakeJellyfinServer
    let world: AppWorld
    let player: PlayerViewModel
    var engine: FakePlaybackEngine { world.engine }

    static func open(
        chapters: [(name: String?, seconds: Int)] = [], sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> HeatAtTenMinutes {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        if !chapters.isEmpty { den.chapters(of: "Heat", chapters) }
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer(sourceLocation: sourceLocation)
        world.engine.landsSeeks = false
        let heat = HeatAtTenMinutes(den: den, world: world, player: player)
        try await heat.plays(600)
        try await world.until({ den.playbackReports.count == 1 }, sourceLocation: sourceLocation)
        return heat
    }

    func plays(_ seconds: Double, _ provenance: PositionProvenance = .observed) async throws {
        try await beat(.playing(seconds, duration: Self.runtime, provenance: provenance))
    }

    func pauses(_ seconds: Double, _ provenance: PositionProvenance = .observed) async throws {
        try await beat(.paused(seconds, duration: Self.runtime, provenance: provenance))
    }

    func buffers(_ seconds: Double, _ provenance: PositionProvenance = .observed) async throws {
        try await beat(.buffering(seconds, duration: Self.runtime, provenance: provenance))
    }

    func beat(_ state: PlaybackState) async throws {
        engine.push(state)
        try await engine.settle()
    }

    /// Commits a seek and returns once it is parked inside the engine, as a seek is until
    /// AVPlayer finishes it. `engine.release(.seek)` lets it come back.
    func commitsASeekTheEngineHolds(to seconds: Double) async throws -> Task<Void, Never> {
        engine.hold(.seek)
        let parked = engine.parkedCount(.seek)
        let commit = Task { await player.commitSeek(to: .seconds(seconds)) }
        try await world.until { () async in engine.parkedCount(.seek) == parked + 1 }
        return commit
    }

    /// Where the bar's playhead is, in seconds.
    var bar: Double { CMTimeGetSeconds(player.currentPosition) }

    /// `seconds` as a fraction of the runtime, as the bar draws it.
    nonisolated static func fraction(_ seconds: Double) -> Double { seconds / CMTimeGetSeconds(runtime) }

    /// The engine calls made since the last seek to `seconds`.
    func callsAfterSeek(to seconds: Double) -> ArraySlice<String> {
        let seek = String(format: "seek(%.1f)", seconds)
        let calls = engine.calls
        guard let at = calls.lastIndex(of: seek) else { return [] }
        return calls[calls.index(after: at)...]
    }

    /// What the stop report told the server, once the player closed.
    func closesReportingStop() async throws -> Int? {
        await world.closePlayer()
        return den.playbackReports.last { $0.kind == .stopped }?.seconds
    }
}

/// A committed seek: the bar shows the target from the commit until the engine reports a frame
/// it observed, and the engine is told where to go and whether to resume.
@MainActor
@Suite("Seeking", .timeLimit(.minutes(1)))
struct PlayerSeekScenarios {
    private static let watchdog = Duration.seconds(35)

    @Test("a seek on direct play moves within the stream and resumes, with no new stream asked of the server")
    func aDirectPlaySeekStaysInTheStream() async throws {
        let heat = try await HeatAtTenMinutes.open()

        await heat.player.commitSeek(to: .seconds(3000))

        try await heat.world.until { heat.callsAfterSeek(to: 3000).contains("play") }
        #expect(heat.engine.isPlayingNow)
        #expect(heat.den.playbackRequests.count == 1)
        #expect(heat.engine.loadedAssets.count == 1)
        #expect(heat.world.engines.count == 1)
    }

    @Test("a seek made while paused moves the picture and stays paused")
    func aPausedSeekStaysPaused() async throws {
        let heat = try await HeatAtTenMinutes.open()
        heat.player.togglePlayPause()
        try await heat.pauses(600)

        await heat.player.commitSeek(to: .seconds(3000))

        try await heat.world.until { heat.callsAfterSeek(to: 3000).contains("pause") }
        #expect(!heat.callsAfterSeek(to: 3000).contains("play"))
        #expect(!heat.engine.isPlayingNow)
        #expect(!heat.player.desiredPlaying)
    }

    @Test("after a seek the bar shows the target, walks with the engine's projection, ignores its stale clock, and follows the first frame it observes")
    func theBarHoldsTheTargetUntilAnObservedFrame() async throws {
        let heat = try await HeatAtTenMinutes.open()

        await heat.player.commitSeek(to: .seconds(3000))
        #expect(heat.bar == 3000)

        var walked: [Double] = []
        for seconds in [3000.0, 3000.5, 3001.0] {
            try await heat.plays(seconds, .projected)
            walked.append(heat.bar)
        }
        #expect(walked == [3000, 3000.5, 3001])

        try await heat.plays(600, .stale)
        try await heat.buffers(600, .stale)
        #expect(heat.bar == 3001)
        #expect(heat.player.flight != nil)

        try await heat.plays(3002.3)
        #expect(heat.bar == 3002.3)
        #expect(heat.player.flight == nil)
        try await heat.plays(3005)
        #expect(heat.bar == 3005)
    }

    @Test("a frame the engine observes after a seek moves the bar there, however far from the target it landed",
          arguments: [600.0, 2990.0, 3060.0])
    func anObservedFrameAnywhereEndsTheSeek(landing: Double) async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))

        try await heat.plays(landing)

        #expect(heat.bar == landing)
        #expect(heat.player.flight == nil)
    }

    @Test("a seek made while paused keeps the target through the engine's paused beats until one is observed")
    func pausedBeatsHoldTheTarget() async throws {
        let heat = try await HeatAtTenMinutes.open()
        heat.player.togglePlayPause()
        try await heat.pauses(600)
        await heat.player.commitSeek(to: .seconds(3000))

        try await heat.pauses(600, .stale)
        #expect(heat.bar == 3000)
        try await heat.pauses(3000, .projected)
        #expect(heat.bar == 3000)

        try await heat.pauses(2998)
        #expect(heat.bar == 2998)
    }

    @Test("a second seek before the first lands shows the newer target until the engine observes a frame")
    func aSecondSeekRetargetsTheBar() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        try await heat.plays(600, .stale)

        await heat.player.commitSeek(to: .seconds(4000))
        try await heat.plays(3001, .stale)
        #expect(heat.bar == 4000)

        try await heat.plays(4001)
        #expect(heat.bar == 4001)
    }

    @Test("a player closed while the engine projects past a seek resumes next time at the target, not the projection")
    func theProjectionNeverBecomesTheResumePoint() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        try await heat.plays(3002, .projected)
        try await heat.plays(3004, .projected)
        #expect(heat.bar == 3004)

        #expect(try await heat.closesReportingStop() == 3000)
    }

    @Test("with no seek of ours outstanding, a stale clock moves nothing and the resume point stays on the last observed frame")
    func aStaleBeatWithNoSeekIsDropped() async throws {
        let heat = try await HeatAtTenMinutes.open()

        try await heat.plays(30, .stale)
        #expect(heat.bar == 600)

        try await heat.plays(3000)
        #expect(heat.bar == 3000)
        #expect(try await heat.closesReportingStop() == 3000)
    }

    @Test("with no seek of ours outstanding, a projected beat moves the bar but never the resume point")
    func aProjectedBeatWithNoSeekMovesOnlyTheBar() async throws {
        let heat = try await HeatAtTenMinutes.open()

        try await heat.plays(3000, .projected)
        #expect(heat.bar == 3000)

        #expect(try await heat.closesReportingStop() == 600)
    }

    @Test("a position the engine cannot name leaves the bar where it was",
          arguments: [CMTime.invalid, .indefinite, .positiveInfinity, .negativeInfinity])
    func aNonFinitePositionIsDropped(position: CMTime) async throws {
        let heat = try await HeatAtTenMinutes.open()

        try await heat.beat(.playing(position: position, duration: HeatAtTenMinutes.runtime, buffered: nil, provenance: .observed))

        #expect(heat.bar == 600)
    }

    @Test("a seek shows its target on the lock screen at once")
    func aSeekReachesNowPlaying() async throws {
        let heat = try await HeatAtTenMinutes.open()
        try #require(heat.world.nowPlaying.shown?.position == 600)

        await heat.player.commitSeek(to: .seconds(3000))

        #expect(heat.world.nowPlaying.shown?.position == 3000)
        #expect(heat.world.nowPlaying.shown?.duration == 10200)
    }

    @Test("a seek the engine says nothing about for 35 s lets the bar go, leaving it on the target")
    func aSilentSeekIsDroppedAfterThirtyFiveSeconds() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        let clock = heat.world.clock

        try await clock.waitForSleep(dueIn: Self.watchdog)
        clock.advance(by: Self.watchdog - .milliseconds(1))
        #expect(clock.pendingSleeps.contains(.milliseconds(1)))
        #expect(heat.player.flight != nil)

        clock.advance(by: .milliseconds(1))
        try await heat.world.until { heat.player.flight == nil }
        #expect(heat.bar == 3000)
        try await heat.plays(3001)
        #expect(heat.bar == 3001)
    }

    /// What reaches the player 10 s into a seek's silence.
    enum Restart: CaseIterable { case secondSeek, staleBeat }

    @Test("a second seek, or a beat from the slow one, gives the bar a fresh 35 s: the first deadline passes without letting it go, and when the bar is let go it stays on the newest target, off the stale clock",
          arguments: Restart.allCases)
    func aSeekOrABeatRestartsTheSilenceBudget(_ restart: Restart) async throws {
        let heat = try await HeatAtTenMinutes.open()
        let clock = heat.world.clock
        await heat.player.commitSeek(to: .seconds(3000))
        try await clock.waitForSleep(dueIn: Self.watchdog)
        clock.advance(by: .seconds(10))

        switch restart {
        case .secondSeek: await heat.player.commitSeek(to: .seconds(4000))
        case .staleBeat: try await heat.buffers(600, .stale)
        }
        try await clock.waitForSleep(dueIn: Self.watchdog)
        #expect(!clock.pendingSleeps.contains(.seconds(25)))
        clock.advance(by: .seconds(25))
        #expect(clock.pendingSleeps.contains(.seconds(10)))
        #expect(heat.player.flight != nil)

        clock.advance(by: .seconds(10))
        try await heat.world.until { heat.player.flight == nil }
        #expect(heat.bar == (restart == .secondSeek ? 4000 : 3000))
    }

    @Test("a stream that fails during a seek leaves nothing of the seek on the bar")
    func aFailureEndsTheSeek() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))

        heat.world.streamFailsToDecode()

        try await heat.world.until { heat.player.phase == .failed(.playback(.decodeFailed)) }
        #expect(heat.player.flight == nil)
        #expect(heat.player.seekSpan == nil)
    }

    @Test("a retry after a failure that came mid-scrub opens the new stream with no scrub on the bar, following its first frame")
    func aRetryStartsWithNoScrub() async throws {
        let heat = try await HeatAtTenMinutes.open()
        heat.player.beginPreview(at: .seconds(2000))
        heat.world.streamFailsToDecode()
        try await heat.world.until { heat.player.phase == .failed(.playback(.decodeFailed)) }
        try #require(heat.player.flight != nil)

        await heat.player.retry()

        try await heat.world.until { heat.world.engines.count == 2 && heat.engine.calls.contains("play") }
        #expect(heat.player.flight == nil)
        try await heat.plays(5)
        #expect(heat.bar == 5)
    }

    @Test("closing the player mid-seek takes the seek off the bar at once")
    func closingEndsTheSeek() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        try #require(heat.player.flight != nil)

        let closing = heat.world.dismissPlayer()

        #expect(heat.player.flight == nil)
        #expect(heat.player.seekSpan == nil)
        await closing.value
    }

    @Test("taps a moment apart seek once, to where the last one left off, and a burst pending at close never seeks")
    func aSeekBurstCommitsOnceAndDiesWithThePlayer() async throws {
        let heat = try await HeatAtTenMinutes.open()
        let clock = heat.world.clock
        let quiet = Duration.milliseconds(400)

        heat.player.scheduleSeek(to: 640)
        heat.player.scheduleSeek(to: 650)
        #expect(heat.player.pendingSeekTarget == 650)
        try await clock.waitForSleep(dueIn: quiet)
        clock.advance(by: quiet)
        try await heat.world.until { heat.engine.calls.contains("seek(650.0)") }
        #expect(!heat.engine.calls.contains("seek(640.0)"))

        heat.player.scheduleSeek(to: 660)
        try await clock.waitForSleep(dueIn: quiet)
        let closing = heat.world.dismissPlayer()
        #expect(heat.player.pendingSeekTarget == nil)
        #expect(!clock.pendingSleeps.contains(quiet))
        clock.advance(by: quiet)
        await closing.value
        #expect(!heat.engine.calls.contains("seek(660.0)"))
    }
}

/// Seeks made while a transcode reloads for an audio switch.
@MainActor
@Suite("Seeking during a reload", .timeLimit(.minutes(1)))
struct PlayerSeekReloadScenarios {
    /// Ran by transcode, ten minutes in, with Japanese and English audio, the server slow to answer
    /// the switch to English.
    private func switchingRanToEnglish() async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel, Task<Void, Never>) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English"),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        world.engine.landsSeeks = false
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        let english = try #require(player.availableAudioTracks.first { $0.displayName == "English" })
        den.holdResponses(to: .playbackInfo)
        let switching = Task { await player.selectAudioTrack(english) }
        try await world.until { den.heldResponseCount == 1 }
        return (den, world, player, switching)
    }

    @Test("a seek made during an audio switch shows its target under the switch's cover, costs no reload of its own, and is where the new stream goes")
    func aSeekDuringASwitchRidesIt() async throws {
        let (den, world, player, switching) = try await switchingRanToEnglish()

        await player.commitSeek(to: .seconds(3000))
        #expect(player.phase == .loading)
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000)

        den.releaseResponses()
        await switching.value

        #expect(den.playbackRequests.count == 2)
        #expect(den.playbackRequests.last?.startSeconds == 600)
        #expect(world.engine.calls.filter { $0.hasPrefix("seek(") }.last == "seek(3000.0)")
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000)
        #expect(player.flight != nil)
        world.engine.push(.playing(3000.5, duration: .seconds(162 * 60)))
        try await world.engine.settle()
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000.5)
    }

    @Test("a seek made during an audio switch that fails is taken by the old stream as it plays on")
    func aSeekDuringAFailedSwitchIsTakenByTheOldStream() async throws {
        let (den, world, player, switching) = try await switchingRanToEnglish()
        await player.commitSeek(to: .seconds(3000))

        den.failNextPlaybackInfo()
        den.releaseResponses()
        await switching.value

        #expect(player.trackSwitchFailure != nil)
        #expect(world.engine.calls.filter { $0.hasPrefix("seek(") } == ["seek(3000.0)"])
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000)
        world.engine.push(.playing(3000.5, duration: .seconds(162 * 60)))
        try await world.engine.settle()
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000.5)
        #expect(world.engine.isPlayingNow)
    }
}
