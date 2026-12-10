import CoreMedia
import Foundation
import ParallaxFeatures
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// The light buffering scrim over a live frame, and the buffered stretch of the bar.
@MainActor
@Suite("Buffering while playing", .timeLimit(.minutes(1)))
struct PlayerStallScenarios {
    private static let debounce = Duration.milliseconds(400)

    @Test("an underrun shows the Buffering scrim only after 400 ms, a frame in between cancels it, and playing again takes it down")
    func anUnderrunIsDebounced() async throws {
        let heat = try await HeatAtTenMinutes.open()
        let clock = heat.world.clock

        try await heat.buffers(600)
        try await clock.waitForSleep(dueIn: Self.debounce)
        #expect(!heat.player.showsStallScrim)
        try await heat.plays(601)
        #expect(!clock.pendingSleeps.contains(Self.debounce))
        #expect(!heat.player.showsStallScrim)

        try await heat.buffers(601)
        try await clock.waitForSleep(dueIn: Self.debounce)
        clock.advance(by: Self.debounce)
        try await heat.world.until { heat.player.showsStallScrim }
        #expect(heat.player.loaderTitle == "Buffering")
        #expect(heat.player.phase == .playing)
        #expect(heat.player.desiredPlaying)

        try await heat.plays(602)
        #expect(!heat.player.showsStallScrim)
    }

    @Test("a seek's own fetch shows the scrim at once, over the target, and its paused landing takes it down")
    func aSeeksFetchShowsTheScrimAtOnce() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))

        try await heat.buffers(3000, .projected)

        #expect(heat.player.showsStallScrim)
        #expect(heat.bar == 3000)
        try await heat.pauses(3000)
        #expect(!heat.player.showsStallScrim)
    }

    @Test("a seek still inside the engine after 400 ms shows the Buffering scrim, with the bar's span, and its landing takes both down")
    func aSlowSeekShowsTheScrimAfterTheDebounce() async throws {
        let heat = try await HeatAtTenMinutes.open()
        let clock = heat.world.clock
        let commit = try await heat.commitsASeekTheEngineHolds(to: 3000)

        try await clock.waitForSleep(dueIn: Self.debounce)
        clock.advance(by: Self.debounce - .milliseconds(1))
        #expect(clock.pendingSleeps.contains(.milliseconds(1)))
        #expect(!heat.player.showsStallScrim)
        #expect(heat.player.seekSpan != nil)

        clock.advance(by: .milliseconds(1))
        try await heat.world.until { heat.player.showsStallScrim }
        #expect(heat.player.loaderTitle == "Buffering")
        #expect(heat.player.seekSpan != nil)

        heat.engine.release(.seek)
        try await heat.world.ends(commit)
        try await heat.plays(3000)
        #expect(!heat.player.showsStallScrim)
        #expect(heat.player.seekSpan == nil)
    }

    /// A playing engine publishes nothing as its seek lands: the next beat is a later tick.
    @Test("a seek the engine finishes inside 400 ms shows no scrim, though no beat has said it landed")
    func aQuickSeekShowsNoScrim() async throws {
        let heat = try await HeatAtTenMinutes.open()
        let clock = heat.world.clock
        let commit = try await heat.commitsASeekTheEngineHolds(to: 3000)
        try await clock.waitForSleep(dueIn: Self.debounce)

        heat.engine.release(.seek)
        try await heat.world.ends(commit)

        #expect(!clock.pendingSleeps.contains(Self.debounce))
        #expect(!heat.player.showsStallScrim)
        #expect(heat.player.seekSpan != nil)
    }

    @Test("a newer seek's wait is not dropped when the seek it replaced comes back from the engine")
    func aReplacedSeekLeavesTheNewerWait() async throws {
        let heat = try await HeatAtTenMinutes.open()
        let clock = heat.world.clock
        let first = try await heat.commitsASeekTheEngineHolds(to: 3000)
        try await clock.waitForSleep(dueIn: Self.debounce)
        let second = Task { await heat.player.commitSeek(to: .seconds(4000)) }
        try await heat.world.until { () async in heat.engine.parkedCount(.seek) == 2 }

        heat.engine.releaseOldest(.seek)
        try await heat.world.ends(first)

        #expect(clock.pendingSleeps.contains(Self.debounce))
        heat.engine.release(.seek)
        try await heat.world.ends(second)
    }

    /// A drag pauses the player before it seeks, and the pause can report after the fetch does.
    @Test("a beat from before the seek leaves the scrim and the bar's span up", arguments: [true, false])
    func aStaleBeatLeavesTheScrimUp(paused: Bool) async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        try await heat.buffers(3000, .projected)

        if paused { try await heat.pauses(600, .stale) } else { try await heat.plays(600, .stale) }

        #expect(heat.player.showsStallScrim)
        #expect(heat.player.seekSpan != nil)
    }

    @Test("a seek no beat answers for 35 s gives up its span, and the scrim stays until a frame arrives")
    func aSeekNeverAnsweredKeepsTheScrim() async throws {
        let heat = try await HeatAtTenMinutes.open()
        let clock = heat.world.clock
        let commit = try await heat.commitsASeekTheEngineHolds(to: 3000)
        try await clock.waitForSleep(dueIn: .seconds(35))

        clock.advance(by: .seconds(35))
        try await heat.world.until { heat.player.seekSpan == nil }

        #expect(heat.player.showsStallScrim)
        heat.engine.release(.seek)
        try await heat.world.ends(commit)
        try await heat.plays(3000)
        #expect(!heat.player.showsStallScrim)
    }

    @Test("closing the player during a seek takes the scrim down with the bar's span, or drops the wait for it",
          arguments: [true, false])
    func closingEndsTheScrim(raised: Bool) async throws {
        let heat = try await HeatAtTenMinutes.open()
        let clock = heat.world.clock
        let commit = try await heat.commitsASeekTheEngineHolds(to: 3000)
        try await clock.waitForSleep(dueIn: Self.debounce)
        if raised {
            clock.advance(by: Self.debounce)
            try await heat.world.until { heat.player.showsStallScrim }
        }

        let closing = heat.world.dismissPlayer()

        #expect(!clock.pendingSleeps.contains(Self.debounce))
        #expect(!heat.player.isStalled)
        #expect(heat.player.seekSpan == nil)
        heat.engine.release(.seek)
        try await heat.world.ends(commit)
        await closing.value
    }

    /// A resumed start: its beats are from before the engine's own resume seek until that lands.
    @Test("with no seek of the player's in flight, a frame from before the engine's own seek takes the scrim down")
    func aStaleFrameWithNoSeekInFlightClearsTheScrim() async throws {
        let heat = try await HeatAtTenMinutes.open()
        try await heat.buffers(600, .stale)
        try #require(heat.player.showsStallScrim)

        try await heat.plays(600, .stale)

        #expect(!heat.player.showsStallScrim)
    }

    /// The stale beat is a seek the engine knows of but the player never asked for; the observed
    /// jump is a scrub in PiP, which the engine never hears of.
    @Test("a fetch for a seek made outside the player shows the scrim at once",
          arguments: [PlaybackState.buffering(600, duration: HeatAtTenMinutes.runtime, provenance: .stale),
                      .buffering(630, duration: HeatAtTenMinutes.runtime)])
    func aFetchForAnOutsideSeekShowsTheScrimAtOnce(fetch: PlaybackState) async throws {
        let heat = try await HeatAtTenMinutes.open()

        try await heat.beat(fetch)

        #expect(heat.player.showsStallScrim)
    }

    @Test("the bar's buffered stretch runs to where the engine has buffered, and goes when the engine reports none")
    func theBufferedStretchFollowsTheEngine() async throws {
        let heat = try await HeatAtTenMinutes.open()

        try await heat.beat(.playing(600, duration: HeatAtTenMinutes.runtime, buffered: .seconds(1200)))
        #expect(heat.player.bufferedFraction == HeatAtTenMinutes.fraction(1200))

        try await heat.beat(.paused(600, duration: HeatAtTenMinutes.runtime))
        #expect(heat.player.bufferedFraction == nil)
    }
}
