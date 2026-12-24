import AVFoundation
import Testing
import ParallaxCoreTestSupport
import ParallaxPlayback

/// What a tuning profile does to the item the engine loads, before it plays.
@Suite("StartupTuning — the loaded item", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct StartupTuningLoadTests {
    @Test(".systemDefault leaves the loaded item's forward buffer at AVFoundation's own")
    func systemDefaultLeavesTheItemAlone() async throws {
        let engine = AVKitEngine(tuning: .systemDefault, clock: TestClock())
        try await engine.load(.fixture(url: AVKitFixtures.tiny))
        let item = try #require(engine.avPlayer.currentItem)
        #expect(item.preferredForwardBufferDuration == AVPlayerItem(url: try AVKitFixtures.tiny).preferredForwardBufferDuration)
        await engine.teardown()
    }

    /// 0 is meaningful ("let AVFoundation choose per item"), not absent.
    @Test("an explicit forward-buffer target is on the loaded item", arguments: [0.0, 1.0, 3.0, 12.5] as [Double])
    func explicitTargetIsOnTheItem(seconds: Double) async throws {
        let engine = AVKitEngine(tuning: StartupTuning(preferredForwardBufferSeconds: seconds), clock: TestClock())
        try await engine.load(.fixture(url: AVKitFixtures.tiny))
        #expect(engine.avPlayer.currentItem?.preferredForwardBufferDuration == seconds)
        await engine.teardown()
    }

    @Test("a per-asset startup buffer overrides the engine tuning and prepareDisplay receives the asset's display hint")
    func perAssetBufferAndDisplayHintAreApplied() async throws {
        let hint = PlayableAsset.DisplayCriteriaHint(refreshRate: 23.976, dynamicRange: .hdr10)
        var capturedHint: PlayableAsset.DisplayCriteriaHint?
        let engine = AVKitEngine(
            tuning: .fastStart,
            clock: TestClock(),
            prepareDisplay: { _, passedHint in capturedHint = passedHint }
        )
        let asset = PlayableAsset(
            url: try AVKitFixtures.tiny,
            startTime: nil,
            preferredStartupBufferSeconds: 1.0,
            displayHint: hint
        )
        try await engine.load(asset)
        #expect(engine.avPlayer.currentItem?.preferredForwardBufferDuration == 1.0)
        #expect(capturedHint == hint)
        await engine.teardown()
    }

    @Test("loading without calling play() reaches .ready and primes at rate 0 without advancing playback until play() is called")
    func loadBeforePlayKeepsPlayheadFrozenUntilPlay() async throws {
        let engine = AVKitEngine(tuning: .fastStart, clock: TestClock())
        let asset = PlayableAsset(
            url: try AVKitFixtures.tiny,
            startTime: nil,
            preferredStartupBufferSeconds: 1.0
        )
        try await engine.load(asset)
        let ready = await engine.firstBeat(within: .seconds(5)) { beat in
            if case .ready = beat.state { return true }
            return false
        }
        #expect(ready != nil)
        #expect(engine.avPlayer.rate == 0)
        // Playing afterwards starts cleanly and releases the per-asset startup buffer cap to 0.
        await engine.play()
        let playing = await engine.firstBeat(within: .seconds(5)) { beat in
            if case .playing = beat.state { return true }
            return false
        }
        #expect(playing != nil)
        #expect(engine.avPlayer.currentItem?.preferredForwardBufferDuration == 0)
        await engine.teardown()
    }
}

/// The forward-buffer target is a startup knob: it buys the first frame sooner. Left on for the
/// session, AVPlayer keeps only that much ahead of the playhead, and the progress bar's buffered
/// layer shrinks back onto the dot between segments.
@Suite("StartupTuning — after startup", .tags(.playsInRealTime), .serialized, .timeLimit(.minutes(1)))
@MainActor
struct StartupTuningReleaseTests {
    @Test("once playback starts, the buffer runs past the startup target")
    func bufferRunsAheadOnceStarted() async throws {
        let server = try HLSLoopbackServer.serving(
            directory: AVKitFixtures.longGOPStream, withholding: [], until: ResponseGate()
        )
        defer { server.stop() }
        let engine = AVKitEngine(tuning: .fastStart, clock: TestClock())
        try await engine.load(.fixture(url: try await server.baseURL().appending(path: "main.m3u8")))
        await engine.play()

        // 13 s segments: under a 3 s target the buffer holds at a segment's end until the
        // playhead nears it, so a 40 s buffer this early means the target let go.
        let ahead = await engine.firstBeat(within: .seconds(6)) { beat in
            guard case .playing(let position, _, let buffered?, _) = beat.state else { return false }
            return CMTimeGetSeconds(buffered) >= 39 && CMTimeGetSeconds(position) < 13
        }
        #expect(ahead != nil, "the buffer never ran past the startup target")
        await engine.teardown()
    }
}
