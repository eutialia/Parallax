import AVFoundation
import Foundation
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport

/// The diagnostics file of one run, on a scratch directory.
private final class RunLog {
    private let directory = URL.temporaryDirectory.appending(path: "failures-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let log: DiagnosticsLog
    var channel: DiagnosticsChannel { log.channel(category: "Player") }

    init() {
        log = DiagnosticsLog(
            directory: directory, exportDirectory: directory.appending(path: "export"),
            defaults: InMemoryDefaults(), clock: TestClock(), now: { Date(timeIntervalSince1970: 1_800_000_000) })
        log.start()
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    var records: [Substring] {
        log.sessions().first.map { log.text(of: $0).split(separator: "\n").filter { $0.contains("[Player]") } } ?? []
    }
}

/// Tears its engine down and releases it, and the `AVPlayer` with it, in the main queue turn after
/// the item fails. Waiting for the engine's own `.failed` beat closes a few turns later, and a
/// record that let go of the player would have read its logs by then.
@MainActor
private final class ClosingPlayer {
    private(set) var engine: AVKitEngine?
    private var failure: NSKeyValueObservation?

    init(_ engine: AVKitEngine) { self.engine = engine }

    func load(_ asset: PlayableAsset) async throws {
        try await engine?.load(asset)
        failure = engine?.avPlayer.currentItem?.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            DispatchQueue.main.async {
                Task.immediate { @MainActor in
                    await self?.engine?.teardown()
                    self?.engine = nil
                }
            }
        }
    }
}

@Suite("AVKitEngine — what a failure leaves in the diagnostics file", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct AVKitFailureRecordTests {
    @Test("a stream whose playlist request dies is recorded with that request, though the player closes at once, and without the server's key or AVFoundation's comments")
    func failedRequestIsNamed() async throws {
        let server = try HLSLoopbackServer { path in
            guard path == "/master.m3u8",
                  let body = try? Data(contentsOf: AVKitFixtures.subtitledStream.appending(path: "master.m3u8"))
            else { return nil }
            return ("application/vnd.apple.mpegurl", body)
        }
        defer { server.stop() }
        let run = RunLog()
        let screen = ClosingPlayer(AVKitEngine(clock: TestClock(), failureLog: run.channel))
        weak let player = screen.engine?.avPlayer
        let stream = try await server.baseURL().appending(path: "master.m3u8")
            .appending(queryItems: [URLQueryItem(name: "ApiKey", value: "0a1b2c3d")])
        try await screen.load(.fixture(url: stream))
        try await requireEventually({ screen.engine == nil }, "the stream never failed", timeout: .seconds(15))

        try await requireEventually({ !run.records.isEmpty }, "the failure was never recorded")
        let record = try #require(run.records.first)
        #expect(record.contains("live=true item=failed"), "\(record)")
        #expect(record.contains("video.m3u8 status=-1005"), "\(record)")
        // The fixture names its three renditions alike, which AVFoundation comments on.
        #expect(record.contains("master.m3u8 status=-12642") && !record.contains("duplicate name"), "\(record)")
        #expect(!record.contains("0a1b2c3d"), "\(record)")
        try await requireEventually({ player == nil }, "the record keeps the player alive")
    }

    @Test("a stream that stalls on a segment the server keeps dropping is recorded at its deadline with the requests AVPlayer made and the ones that failed, without AVFoundation's comments")
    func stalledRequestsAreListed() async throws {
        let server = try HLSLoopbackServer { path in
            guard path != Stall.midPlayback.withheld,
                  let body = try? Data(contentsOf: AVKitFixtures.longGOPStream.appending(path: String(path.dropFirst())))
            else { return nil }
            return (path.hasSuffix("m3u8") ? "application/vnd.apple.mpegurl" : "video/mp4", body)
        }
        defer { server.stop() }
        let run = RunLog()
        let clock = TestClock()
        let engine = AVKitEngine(clock: clock, failureLog: run.channel)
        let log = PositionBeatLog(engine)
        try await engine.load(.fixture(url: try await server.baseURL().appending(path: "main.m3u8")))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
        await engine.seek(to: .seconds(25))
        await engine.play()
        try await requireEventually({ log.beats.contains { $0.isBuffering && $0.seconds >= 25 } },
                                    "playback never stalled on the dropped segment")
        try await requireEventually({ server.pathsRequested.contains(Stall.midPlayback.withheld) },
                                    "the segment was never asked for")
        try await clock.waitForSleep(dueIn: .seconds(45))
        clock.advance(by: .seconds(45))
        try await requireEventually({ log.failure != nil }, "the deadline never failed the stream")
        log.stop()
        await engine.teardown()

        try await requireEventually({ !run.records.isEmpty }, "the expiry was never recorded")
        let record = try #require(run.records.first)
        // What the engine was doing when it gave up. The failure pauses the player.
        #expect(record.contains("AVKit stall watchdog expired: item=ready transport=waiting"), "\(record)")
        #expect(record.contains("hlsRequests=main.m3u8 reqs="), "\(record)")
        // AVFoundation gives no address for a segment that failed.
        #expect(record.contains("hlsErrors=— status=-1005"), "\(record)")
        #expect(!record.contains("connection was lost"), "\(record)")
    }
}
