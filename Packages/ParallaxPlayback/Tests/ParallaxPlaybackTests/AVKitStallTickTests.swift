// No end reaches: a position tick AVPlayer delivers while the stream is stalled. It sends one now and then on a busy machine, and nothing outside can ask it to.
import AVFoundation
import Foundation
import Testing
import ParallaxCoreTestSupport
import ParallaxPlaybackTestSupport
@testable import ParallaxPlayback

@Suite("AVKitEngine — a tick during a stall", .timeLimit(.minutes(1)))
@MainActor
struct AVKitStallTickTests {
    @Test("a stalled stream fails 45 s after it stalled, even when the player reports its position meanwhile")
    func tickLeavesTheDeadlineRunning() async throws {
        let gate = ResponseGate()
        let server = try HLSLoopbackServer.serving(
            directory: AVKitFixtures.longGOPStream, withholding: [Stall.midPlayback.withheld], until: gate)
        defer {
            gate.open()
            server.stop()
        }
        let clock = TestClock()
        let engine = AVKitEngine(clock: clock)
        let log = PositionBeatLog(engine)
        let session = try await engine.load(.fixture(url: try await server.baseURL().appending(path: "main.m3u8")))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
        await engine.seek(to: .seconds(25))
        await engine.play()
        try await requireEventually({ log.beats.contains { $0.isBuffering && $0.seconds >= 25 } },
                                    "playback never stalled on the withheld segment")
        try await clock.waitForSleep(dueIn: .seconds(45))
        clock.advance(by: .seconds(30))

        engine.emitTimeUpdate(at: engine.avPlayer.currentTime(), of: try #require(engine.avPlayer.currentItem), from: session)
        clock.advance(by: .seconds(15))

        try await requireEventually({ log.failure == .networkStalled }, "the tick started the deadline over")
        log.stop()
        await engine.teardown()
    }
}
