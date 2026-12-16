#if DEBUG
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// What the player's debug panel says about the stream on screen: its route to AVPlayer and why,
/// each stream's fate, the open's timing, the engine's numbers, and what looks wrong.
@MainActor
@Suite("Player debug panel", .timeLimit(.minutes(1)))
struct PlayerDebugPanelScenarios {
    private static let runtime = Duration.seconds(162 * 60)

    private func rows(_ section: String, of panel: PlaybackDebugPanel) -> [String] {
        panel.sections.first { $0.title == section }?.rows.map { "\($0.label): \($0.value)" } ?? []
    }

    private func openSMBFilm(_ contents: Data = AppWorld.mp4Bytes, named name: String = "Heat.mp4") async throws -> (AppWorld, PlayerViewModel) {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(named: name, contents: contents)
        return (world, try await world.openPlayer())
    }

    private func ranServer() -> FakeJellyfinServer {
        FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English", codec: "dts", channels: 6),
            ], subtitles: [
                FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .image, isEmbedded: true),
            ])
    }

    private func openRan(on den: FakeJellyfinServer) async throws -> (AppWorld, PlayerViewModel) {
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: try await world.session(on: den))
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        return (world, player)
    }

    private func deliveryProbeFires(in world: AppWorld) async throws {
        try await world.clock.waitForSleep(dueIn: .seconds(2))
        world.clock.advance(by: .seconds(2))
    }

    @Test("an MP4 on a share reads as direct, with each stream copied and no bridge section")
    func directFile() async throws {
        let (world, player) = try await openSMBFilm()

        let panel = await player.debugPanel()

        #expect(panel.verdict == "Direct: AVPlayer reads the file as stored")
        #expect(panel.reason == nil)
        #expect(rows("Streams", of: panel) == ["Video: h264, copied", "Audio: aac, copied"])
        #expect(rows("Bridge", of: panel).isEmpty)
        #expect(panel.problems.isEmpty)
        await world.closePlayer()
    }

    @Test("a Matroska film reads as bridged with its container as the reason, and the bridge section counts what AVPlayer fetched")
    func bridgedFile() async throws {
        let (world, player) = try await openSMBFilm(try AppWorld.film(), named: "Heat.mkv")
        #expect(rows("Bridge", of: await player.debugPanel()).first == "Requests: 0")

        try await world.engineFetchesTheWholeFilm()
        try await world.until { () async in rows("Bridge", of: await player.debugPanel()).first != "Requests: 0" }
        let panel = await player.debugPanel()

        #expect(panel.verdict == "Bridged: repackaged on this device, nothing converted")
        #expect(panel.reason == "container: mkv")
        #expect(rows("Streams", of: panel) == ["Video: h264, copied", "Audio: aac, copied"])
        let bridge = rows("Bridge", of: panel)
        #expect(bridge.prefix(4).map { $0.prefix { $0 != ":" } } == ["Requests", "Sent to AVPlayer", "Read from source", "Slowest first byte"])
        #expect(bridge[1] != "Sent to AVPlayer: 0 KB")
    }

    @Test("a Jellyfin direct play lists the server's streams and gives no reason")
    func jellyfinDirectPlay() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English", codec: "dts", channels: 6),
            ])
        let (world, player) = try await openRan(on: den)

        let panel = await player.debugPanel()

        #expect(panel.verdict == "Direct Play: the server sends the file as stored")
        #expect(panel.reason == nil)
        #expect(rows("Streams", of: panel) == [
            "Video: h264 · 1920×1080", "Audio 1: Japanese · aac · 2 ch", "Audio 2: English · dts · 6 ch",
        ])
        await world.closePlayer()
    }

    @Test("a transcode says it is still asking until the server's job answers, then names what the job converts and why")
    func transcodeNamesItsJob() async throws {
        let den = ranServer()
        den.transcodeJob(of: "Ran", .init(copiesVideo: true, copiesAudio: false))
        let (world, player) = try await openRan(on: den)
        #expect(await player.debugPanel().verdict == "Transcode: asking the server what it converts")

        try await deliveryProbeFires(in: world)
        try await world.until { player.transcodeDelivery != nil }
        let panel = await player.debugPanel()

        #expect(panel.verdict == "Remux: the server copies video and converts audio to aac")
        #expect(panel.reason == "ContainerNotSupported")
        #expect(rows("Streams", of: panel).contains("Audio 1: Japanese · aac · 2 ch · selected"))
    }

    @Test("a transcode whose job re-encodes the picture says so")
    func transcodeReencodes() async throws {
        let den = ranServer()
        den.transcodeJob(of: "Ran", .init(copiesVideo: false, copiesAudio: false))
        let (world, player) = try await openRan(on: den)
        try await deliveryProbeFires(in: world)
        try await world.until { player.transcodeDelivery != nil }

        #expect(await player.debugPanel().verdict == "Transcode: the server converts video to h264 and audio to aac")
    }

    @Test("a transcode the server never describes says the server did not say")
    func transcodeNeverDescribed() async throws {
        let (world, player) = try await openRan(on: ranServer())
        for wait in [Duration.seconds(2), .seconds(5)] {
            try await world.clock.waitForSleep(dueIn: wait)
            world.clock.advance(by: wait)
        }
        try await world.until { player.deliveryProbeExhausted }

        #expect(await player.debugPanel().verdict == "Transcode: the server did not say what it converts")
    }

    @Test("the engine's numbers fill the now section, its errors are the problems, and its raw state is kept apart")
    func engineNumbers() async throws {
        let (world, player) = try await openSMBFilm()
        world.engine.reports(PlaybackDebugInfo(
            presentationWidth: 1920, presentationHeight: 1080, renderedFrameRate: 23.976,
            indicatedBitrate: 8_000_000, observedBitrate: 640_000, droppedVideoFrames: 3,
            bufferedSeconds: 18.44, playheadSeconds: 61.25, loadedRanges: ["60.0–79.7"],
            itemStatus: "ready", selectedAudible: "English", transportState: "playing", stallCount: 1,
            bytesTransferred: 5 << 20, errorLogTail: ["-12889 @v-41.m4s: no response"],
            accessLogTail: ["v.m3u8 reqs=4"]))

        let panel = await player.debugPanel()

        #expect(rows("Streams", of: panel).suffix(2) == ["Decoding: 1920×1080 · 24 fps", "Audio playing: English"])
        #expect(rows("Now", of: panel) == [
            "Transport: playing", "Buffer ahead: 18.4 s", "Stalls: 1", "Dropped frames: 3",
            "Network: 640 kbps observed · 8.0 Mbps indicated", "Received: 5.0 MB",
        ])
        #expect(panel.problems == ["-12889 @v-41.m4s: no response"])
        #expect(panel.engine.map { "\($0.label): \($0.value)" } == [
            "Item: ready", "Playhead: 61.2 s", "Buffered ranges: 60.0–79.7", "Request 1: v.m3u8 reqs=4",
        ])
    }

    @Test("the open section splits the first frame's wait into finding the stream and loading it")
    func openTiming() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        let seen = await world.nas.operationGate.arrivalCount
        await world.nas.operationGate.close()
        let opening = Task { try await world.openPlayer() }
        await world.nas.operationGate.awaitArrivals(seen + 1)
        world.clock.advance(by: .milliseconds(611))
        await world.nas.operationGate.open()
        let player = try await opening.value
        #expect(rows("Open", of: await player.debugPanel()).isEmpty)

        world.clock.advance(by: .milliseconds(400))
        try await world.streamPlays(at: .seconds(1), of: .seconds(600))

        #expect(rows("Open", of: await player.debugPanel()) == [
            "First frame: 1011 ms", "Finding the stream: 611 ms", "Loading it: 400 ms", "Started by: a tap",
        ])
    }

    @Test("a wait before the engine is asked to play, here its load, is the open's everything else")
    func openTimingBeyondFindingAndLoading() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        world.engines.holdsLoads = true
        let opening = Task { try await world.openPlayer() }
        try await world.until { () async -> Bool in world.engines.count > 0 && world.engine.hasParked(.load) }
        world.clock.advance(by: .milliseconds(250))
        world.engine.release(.load)
        let player = try await opening.value

        world.clock.advance(by: .milliseconds(400))
        try await world.streamPlays(at: .seconds(1), of: .seconds(600))

        #expect(rows("Open", of: await player.debugPanel()) == [
            "First frame: 650 ms", "Finding the stream: 0 ms", "Loading it: 400 ms", "Everything else: 250 ms",
            "Started by: a tap",
        ])
    }

    @Test("a retry drops the last open's timing until its own first frame plays")
    func retryDropsTheLastOpen() async throws {
        let (world, player) = try await openSMBFilm()
        world.clock.advance(by: .milliseconds(400))
        try await world.streamPlays(at: .seconds(1), of: .seconds(600))
        #expect(rows("Open", of: await player.debugPanel()).first == "First frame: 400 ms")
        world.streamFailsToDecode()
        try await world.until { if case .failed = player.phase { true } else { false } }

        await player.retry()
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }
        #expect(rows("Open", of: await player.debugPanel()).isEmpty)

        world.clock.advance(by: .milliseconds(250))
        try await world.streamPlays(at: .seconds(1), of: .seconds(600))
        #expect(rows("Open", of: await player.debugPanel()).last == "Started by: a retry")
    }

    @Test("a burned-in subtitle the server paints is marked selected and burning in, with nothing reported wrong")
    func burnInPainted() async throws {
        let (world, player) = try await openRan(on: ranServer())
        #expect(rows("Subtitles", of: await player.debugPanel()) == ["Subtitle 3: English · pgssub · Encode"])

        await player.selectSubtitleTrack(try #require(player.availableSubtitleTracks.first { $0.isBurnedIn }))
        #expect(world.engine.loadedAssets.count == 2)
        let panel = await player.debugPanel()

        #expect(rows("Subtitles", of: panel) == [
            "Subtitle 3: English · pgssub · Encode · selected", "Server: delivers as Encode · burning in",
            "Drawn by AVPlayer: none",
        ])
        #expect(panel.problems.isEmpty)
    }
}
#endif
