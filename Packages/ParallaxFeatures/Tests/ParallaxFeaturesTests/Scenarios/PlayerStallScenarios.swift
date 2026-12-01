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
