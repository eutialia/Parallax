import AVFoundation
import CoreMedia
import Foundation
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport

/// Where AVPlayer waits with no deadline of its own: on the stream's first playlist, on the
/// segment it needs to start after it turned ready, or on the segment after the one playing.
enum Stall: String, CaseIterable, CustomTestStringConvertible {
    case beforeReady
    case atStart
    case midPlayback

    var testDescription: String { rawValue }

    /// The long-GOP stream's segments are 13 s long, and AVPlayer turns ready on two of them.
    /// The subtitled stream's are 2 s long: it turns ready on one and waits for more to start.
    var stream: URL {
        get throws { self == .atStart ? try AVKitFixtures.subtitledStream : try AVKitFixtures.longGOPStream }
    }

    var playlist: String { self == .atStart ? "master.m3u8" : "main.m3u8" }

    var withheld: String {
        switch self {
        case .beforeReady: "/main.m3u8"
        case .atStart: "/video-1.m4s"
        case .midPlayback: "/seg2.mp4"
        }
    }
}

extension PositionBeatLog {
    /// Returns once playback has run into `Stall.midPlayback`'s segment, which starts at 26 s. A slow
    /// machine also waits at 25 s, where these tests start playing, and then plays on.
    func waitForStallMidPlayback(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await requireEventually({ beats.contains { $0.isBuffering && $0.seconds > 25.5 } },
                                    "playback never stalled on the withheld segment", sourceLocation: sourceLocation)
    }
}

@Suite("AVKitEngine — playing what the app plays", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct AVKitEngineEndTests {
    @Test("a file that never becomes ready fails at 30 s, and one that turns ready and never starts, or stalls mid-playback, fails as a stall at 45 s",
          arguments: Stall.allCases)
    func watchdogsFireOnARealStall(stall: Stall) async throws {
        let gate = ResponseGate()
        let server = try HLSLoopbackServer.serving(
            directory: try stall.stream, withholding: [stall.withheld], until: gate)
        defer {
            gate.open()
            server.stop()
        }
        let clock = TestClock()
        let engine = AVKitEngine(clock: clock)
        let log = PositionBeatLog(engine)
        try await engine.load(.fixture(url: try await server.baseURL().appending(path: stall.playlist)))

        let deadline: Duration
        let expected: PlaybackError
        switch stall {
        case .beforeReady:
            (deadline, expected) = (.seconds(30), .loadTimedOut)
            await engine.play()
            try await clock.waitForSleep(dueIn: deadline)
        case .atStart:
            (deadline, expected) = (.seconds(45), .networkStalled)
            await engine.play()
            try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
            // The load deadline ends when the stream turns ready; the stall's takes over.
            try await pollUntil { clock.pendingSleeps == [deadline] }
            #expect(clock.pendingSleeps == [deadline])
        case .midPlayback:
            (deadline, expected) = (.seconds(45), .networkStalled)
            try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
            await engine.seek(to: .seconds(25))
            await engine.play()
            try await log.waitForStallMidPlayback()
            // The load deadline `play()` armed ends with the first beat; until then it would fire first.
            try await pollUntil { clock.pendingSleeps == [deadline] }
            #expect(clock.pendingSleeps == [deadline])
        }

        clock.advance(by: deadline - .seconds(1))
        #expect(clock.pendingSleeps == [.seconds(1)], "the deadline moved or fired early: \(clock.pendingSleeps)")
        #expect(log.failure == nil)
        clock.advance(by: .seconds(1))
        try await pollUntil { log.failure != nil }
        #expect(log.failure == expected)
        log.stop()
        await engine.teardown()
    }

    /// The app calls `play()` again before a stream is ready whenever a reload or the user
    /// resumes it, and each call starts the load deadline over.
    @Test("a stream that plays after two play() calls has no deadline left to fail it")
    func secondPlayLeavesOneLoadDeadline() async throws {
        let server = try HLSLoopbackServer.serving(
            directory: AVKitFixtures.longGOPStream, withholding: [], until: ResponseGate())
        defer { server.stop() }
        let clock = TestClock()
        let engine = AVKitEngine(clock: clock)
        let log = PositionBeatLog(engine)
        try await engine.load(.fixture(url: try await server.baseURL().appending(path: "main.m3u8")))
        await engine.play()
        await engine.play()
        try await requireEventually({ log.beats.contains { !$0.isBuffering && $0.provenance == .observed && $0.seconds > 0.5 } },
                                    "the stream never played", timeout: .seconds(15))

        try await pollUntil { clock.pendingSleeps.isEmpty }
        #expect(clock.pendingSleeps.isEmpty, "a deadline outlived the load: \(clock.pendingSleeps)")
        clock.advance(by: .seconds(30))
        let mark = log.beats.count
        try await requireEventually({ log.beats.dropFirst(mark).contains { $0.provenance == .observed } },
                                    "the stream stopped playing", timeout: .seconds(15))
        #expect(log.failure == nil)
        log.stop()
        await engine.teardown()
    }

    /// The app keeps the engine through `.failed`, so the item stays mounted under the error
    /// scrim and AVPlayer recovers on its own once the link is back. Playing on would be audio
    /// nobody can pause, and a beat from the recovery would put playback back over the error.
    @Test("a stream whose link comes back after its deadline stays failed: the player stops and publishes nothing more",
          arguments: Stall.allCases)
    func recoveryAfterTheDeadlineStaysFailed(stall: Stall) async throws {
        let gate = ResponseGate()
        let server = try HLSLoopbackServer.serving(
            directory: try stall.stream, withholding: [stall.withheld], until: gate)
        defer {
            gate.open()
            server.stop()
        }
        let clock = TestClock()
        let engine = AVKitEngine(clock: clock)
        let log = PositionBeatLog(engine)
        try await engine.load(.fixture(url: try await server.baseURL().appending(path: stall.playlist)))
        let deadline: Duration
        switch stall {
        case .beforeReady:
            deadline = .seconds(30)
            await engine.play()
        case .atStart:
            deadline = .seconds(45)
            await engine.play()
            try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
        case .midPlayback:
            deadline = .seconds(45)
            try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
            await engine.seek(to: .seconds(25))
            await engine.play()
            try await log.waitForStallMidPlayback()
        }
        try await pollUntil { clock.pendingSleeps == [deadline] }
        clock.advance(by: deadline)
        try await requireEventually({ log.failure != nil }, "the deadline never failed the stream")
        let published = (beats: log.beats.count, inventories: log.readyInventories.count)

        gate.open()
        let item = try #require(engine.avPlayer.currentItem)
        switch stall {
        case .beforeReady:
            try await requireEventually({ item.status == .readyToPlay }, "the stream never recovered",
                                        timeout: .seconds(15))
            // Joins the loads the engine's inventory waits on, so a `.ready` it let through is in.
            let asset = try #require(item.asset as? AVURLAsset)
            _ = try? await asset.loadMediaSelectionGroup(for: .audible)
            _ = try? await asset.loadMediaSelectionGroup(for: .legible)
        case .atStart:
            try await requireEventually({ item.loadedTimeRanges.contains { $0.timeRangeValue.end.seconds >= 4 } },
                                        "the withheld segment never arrived", timeout: .seconds(15))
        case .midPlayback:
            try await requireEventually({ item.loadedTimeRanges.contains { $0.timeRangeValue.end.seconds >= 39 } },
                                        "the withheld segment never arrived", timeout: .seconds(15))
        }

        #expect(engine.avPlayer.rate == 0, "the player plays on under the error")
        #expect(log.beats.count == published.beats, "\(log.beats.dropFirst(published.beats))")
        #expect(log.readyInventories.count == published.inventories)
        log.stop()
        await engine.teardown()
    }

    /// A seek during a stall is the viewer asking again, so it gets the whole wait.
    @Test("a seek during a stall starts its 45 s over")
    func seekDuringAStallStartsItsDeadlineOver() async throws {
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
        try await engine.load(.fixture(url: try await server.baseURL().appending(path: "main.m3u8")))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
        await engine.seek(to: .seconds(24))
        await engine.play()
        try await log.waitForStallMidPlayback()
        try await pollUntil { clock.pendingSleeps == [.seconds(45)] }
        clock.advance(by: .seconds(30))

        // Back into the part already buffered, which is still short of the withheld segment.
        await engine.seek(to: .seconds(25.5))
        try await requireEventually({ clock.pendingSleeps == [.seconds(45)] },
                                    "the deadline did not start over: \(clock.pendingSleeps)")
        clock.advance(by: .seconds(44))
        #expect(log.failure == nil)
        clock.advance(by: .seconds(1))
        try await requireEventually({ log.failure != nil }, "the deadline never failed the stream")
        #expect(log.failure == .networkStalled)
        log.stop()
        await engine.teardown()
    }

    @Test("a speed set while the stream waits for a segment is the speed it plays at once the segment comes")
    func speedSetInAStallHolds() async throws {
        let gate = ResponseGate()
        let server = try HLSLoopbackServer.serving(
            directory: AVKitFixtures.longGOPStream, withholding: [Stall.midPlayback.withheld], until: gate)
        defer {
            gate.open()
            server.stop()
        }
        let engine = AVKitEngine(clock: TestClock())
        let log = PositionBeatLog(engine)
        try await engine.load(.fixture(url: try await server.baseURL().appending(path: "main.m3u8")))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
        await engine.seek(to: .seconds(25))
        await engine.play()
        try await requireEventually({ engine.avPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate },
                                    "the stream never waited")

        await engine.setRate(1.5)
        gate.open()

        try await requireEventually({ engine.avPlayer.timeControlStatus == .playing }, "the stream never played",
                                    timeout: .seconds(15))
        #expect(engine.avPlayer.rate == 1.5)
        log.stop()
        await engine.teardown()
    }

    @Test("a speed set while paused does not start playback, and one set while it plays is the speed at once")
    func speedSetWhilePausedOrPlaying() async throws {
        let engine = AVKitEngine(clock: TestClock())
        let log = PositionBeatLog(engine)
        try await engine.load(.fixture(url: AVKitFixtures.tiny))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the film never got ready")

        await engine.setRate(1.5)

        #expect(engine.avPlayer.rate == 0)
        await engine.play()
        #expect(engine.avPlayer.rate == 1.5)

        try await requireEventually({ engine.avPlayer.timeControlStatus == .playing }, "the film never played")
        await engine.setRate(0.5)
        #expect(engine.avPlayer.rate == 0.5)
        log.stop()
        await engine.teardown()
    }

    @Test("a load after a failure publishes again")
    func loadAfterAFailurePublishes() async throws {
        let engine = AVKitEngine(clock: TestClock())
        let log = PositionBeatLog(engine)
        // A closed loopback port refuses the connection at once.
        try await engine.load(.fixture(url: try #require(URL(string: "http://127.0.0.1:1/not-a-stream.m3u8"))))
        try await requireEventually({ log.failure != nil }, "the refused stream never failed", timeout: .seconds(15))

        try await engine.load(.fixture(url: AVKitFixtures.tiny))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the load after the failure never got ready",
                                    timeout: .seconds(15))
        log.stop()
        await engine.teardown()
    }

    /// The streams a Jellyfin server lists for the subtitled stream, numbered as Jellyfin numbers
    /// them: the video first. The English stream carries a title of its own.
    private static let subtitledStreams = [
        MediaStreamInfo(index: 0, kind: .video, displayTitle: "H264", language: nil, codec: "h264", channels: nil,
                        isExternal: false, isForced: false, isDefault: true),
        MediaStreamInfo(index: 1, kind: .subtitle, displayTitle: "English - WEBVTT", title: "English CC", language: "eng",
                        codec: "webvtt", channels: nil, isExternal: false, isForced: false, isDefault: false),
        MediaStreamInfo(index: 2, kind: .subtitle, displayTitle: "French - Forced - WEBVTT", language: "fre", codec: "webvtt",
                        channels: nil, isExternal: false, isForced: true, isDefault: false),
        MediaStreamInfo(index: 3, kind: .subtitle, displayTitle: "German - WEBVTT", language: "ger", codec: "webvtt",
                        channels: nil, isExternal: false, isForced: false, isDefault: false),
    ]

    /// The manifest says NAME="Unknown" for every rendition, and AVFoundation names each by its
    /// LANGUAGE instead. The server titles the English one "English CC", which says no more than
    /// its language and its kind.
    @Test("choosing a subtitle a Jellyfin stream offers shows that subtitle's cues, and the menu names it by its language")
    func jellyfinSubtitleChoice() async throws {
        let server = try HLSLoopbackServer.serving(
            directory: AVKitFixtures.subtitledStream, withholding: [], until: ResponseGate())
        defer { server.stop() }
        let engine = AVKitEngine(clock: TestClock())
        let log = PositionBeatLog(engine)
        try await engine.load(PlayableAsset(
            url: try await server.baseURL().appending(path: "master.m3u8"), startTime: nil,
            mediaStreams: Self.subtitledStreams))
        let cues = ShownCues(on: try #require(engine.avPlayer.currentItem))
        await engine.play()
        try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
        let offered = log.readyInventories[0].subtitles

        #expect(offered.map(\.displayName) == ["English", "German"], "\(offered)")
        #expect(offered.map(\.detailLabel) == [Self.subtitledStreams[1].trackDetailLabel, Self.subtitledStreams[3].trackDetailLabel])
        // Each cue names the rendition it was written for.
        let written = ["en": "eng", "de": "deu"]
        for track in offered.reversed() {
            await engine.setSubtitleTrack(track)
            let expected = try #require(written[track.languageCode ?? ""], "\(track)")
            try await pollUntil({ cues.latest == expected }, timeout: .seconds(4))
            #expect(cues.latest == expected, "chose \(track.displayName)")
        }
        log.stop()
        await engine.teardown()
    }

    /// The file's one audio track has no name and an undetermined language, as a transcode's often
    /// does; the server picked stream 3 as the default.
    @Test("an unnamed audio track of a Jellyfin stream is named and described from the server's default stream")
    func jellyfinAudioNaming() async throws {
        let streams = [
            MediaStreamInfo(index: 1, kind: .audio, displayTitle: "Commentary - AAC - Stereo", title: "Commentary",
                            language: "eng", codec: "aac", channels: 2, isExternal: false, isForced: false, isDefault: false),
            MediaStreamInfo(index: 3, kind: .audio, displayTitle: "English - TrueHD 7.1 - Default", language: "eng",
                            codec: "truehd", channels: 8, isExternal: false, isForced: false, isDefault: true),
        ]
        let engine = AVKitEngine(clock: TestClock())
        let log = PositionBeatLog(engine)
        try await engine.load(PlayableAsset(
            url: try AVKitFixtures.subtitled, startTime: nil, mediaStreams: streams, defaultAudioStreamIndex: 3))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the file never got ready")
        let audio = log.readyInventories[0].audio
        log.stop()
        await engine.teardown()

        let english = try #require(TrackDisplay.languageName("eng"))
        #expect(audio.map(\.displayName) == [english], "\(audio)")
        #expect(audio.map(\.detailLabel) == [streams[1].trackDetailLabel])
    }

    /// The playlist marks its English rendition as transcribing dialog and describing sound, and
    /// AVFoundation names it "English SDH".
    @Test("a subtitle a stream marks as for the hard of hearing is listed under its language and marked SDH")
    func hardOfHearingSubtitleIsMarked() async throws {
        let server = try HLSLoopbackServer.serving(
            directory: AVKitFixtures.subtitledStream, withholding: [], until: ResponseGate())
        defer { server.stop() }
        let engine = AVKitEngine(clock: TestClock())
        let log = PositionBeatLog(engine)
        try await engine.load(.fixture(url: try await server.baseURL().appending(path: "hard-of-hearing.m3u8")))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
        let offered = log.readyInventories[0].subtitles
        log.stop()
        await engine.teardown()

        #expect(offered.map(\.displayName) == ["en", "de"].map { TrackDisplay.languageName($0) }, "\(offered)")
        #expect(offered.map(\.isSDH) == [true, false])
    }

    /// AVFoundation names a file's audio tracks by their languages; only the server has the
    /// title the file gives its Japanese track.
    @Test("an audio track of a Jellyfin file is named by its language, with the title the server has for it after")
    func jellyfinAudioKeepsTheServersTitle() async throws {
        let streams = [
            MediaStreamInfo(index: 1, kind: .audio, displayTitle: "AAC 1.0 - English - AAC - Mono - Default", title: "AAC 1.0",
                            language: "eng", codec: "aac", channels: 1, isExternal: false, isForced: false, isDefault: true),
            MediaStreamInfo(index: 2, kind: .audio, displayTitle: "Commentary - Japanese - Dolby Digital - 5.1", title: "Commentary",
                            language: "jpn", codec: "ac3", channels: 6, isExternal: false, isForced: false, isDefault: false),
        ]
        let engine = AVKitEngine(clock: TestClock())
        let log = PositionBeatLog(engine)
        try await engine.load(PlayableAsset(
            url: try AVKitFixtures.chapterTrack, startTime: nil, mediaStreams: streams, defaultAudioStreamIndex: 1))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the file never got ready")
        let audio = log.readyInventories[0].audio
        log.stop()
        await engine.teardown()

        let english = try #require(TrackDisplay.languageName("eng")), japanese = try #require(TrackDisplay.languageName("jpn"))
        #expect(audio.map(\.displayName) == [english, "\(japanese) — Commentary"], "\(audio)")
    }

    /// The file's three audio tracks are all English: AAC, AC-3, AAC. AVFoundation lists them in
    /// that order, and calls the second "English Dolby Digital" to tell it from the first.
    @Test("each audio track of a Jellyfin file with several in one language takes the title of the server's stream at its place")
    func jellyfinAudioInOneLanguageJoinsByPlace() async throws {
        let stream = { (index: Int, title: String?, codec: String, channels: Int) in
            MediaStreamInfo(index: index, kind: .audio, displayTitle: nil, title: title, language: "eng", codec: codec,
                            channels: channels, isExternal: false, isForced: false, isDefault: index == 1)
        }
        let streams = [stream(1, "AAC 1.0", "aac", 1), stream(2, "Director's Commentary", "ac3", 6), stream(3, "Cast Commentary", "aac", 1)]
        let file = try #require(
            Bundle.module.url(forResource: "three-english-audio", withExtension: "mp4", subdirectory: "Fixtures/demux"))
        let engine = AVKitEngine(clock: TestClock())
        let log = PositionBeatLog(engine)
        try await engine.load(PlayableAsset(url: file, startTime: nil, mediaStreams: streams, defaultAudioStreamIndex: 1))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the file never got ready")
        let audio = log.readyInventories[0].audio
        let group = try #require(try await engine.avPlayer.currentItem?.asset.loadMediaSelectionGroup(for: .audible))
        log.stop()
        await engine.teardown()

        let english = try #require(TrackDisplay.languageName("eng"))
        #expect(audio.map(\.displayName) == [english, "\(english) — Director's Commentary", "\(english) — Cast Commentary"], "\(audio)")
        #expect(audio.map(\.detailLabel) == streams.map(\.trackDetailLabel))
        let stored = group.options.map { $0.mediaSubTypes.map(\.uint32Value) }
        #expect(stored == [[kAudioFormatMPEG4AAC], [kAudioFormatAC3], [kAudioFormatMPEG4AAC]])
    }

    /// Left to itself, AVPlayer offers "CC" for a playlist that says nothing about captions, and
    /// a transcription of the audio for any stream that has some.
    @Test("a file played through the bridge offers no subtitle AVPlayer made up")
    func bridgedFileOffersNoSubtitleOfAVPlayersOwn() async throws {
        let file = try await DeliveredFile.start("four-audio-tracks")
        let engine = AVKitEngine(clock: TestClock())
        let log = PositionBeatLog(engine)
        try await engine.load(.fixture(url: file.delivery.url))
        try await requireEventually({ !log.readyInventories.isEmpty }, "the stream never got ready")
        let offered = log.readyInventories[0].subtitles
        log.stop()
        await engine.teardown()
        await file.stop()

        #expect(offered.map(\.displayName) == [])
    }

    @Test("a bridged file plays through the app's engine")
    func bridgedFilePlays() async throws {
        let file = try await DeliveredFile.start("frame-numbers")
        let engine = AVKitEngine(clock: TestClock())
        let log = PositionBeatLog(engine)
        try await engine.load(.fixture(url: file.delivery.url))
        let screen = AVPlayerItemVideoOutput.numberedPictures()
        try #require(engine.avPlayer.currentItem).add(screen)
        engine.avPlayer.isMuted = true
        await engine.play()

        try await requireEventually({ log.beats.contains { !$0.isBuffering && $0.provenance == .observed && $0.seconds >= 1 } },
                                    "the engine never played a second of it", timeout: .seconds(15))
        let shown = await screen.framesShown(for: .seconds(1))
        #expect(shown.count > 12, "\(shown.count) pictures shown in a second")
        let misplaced = shown.filter { !$0.isTheSourceFrameForItsTime }
        #expect(misplaced.isEmpty, "\(misplaced)")
        #expect(log.failure == nil)
        log.stop()
        await engine.teardown()
        await file.stop()
    }
}

/// The text of every cue an item shows, as it shows it.
@MainActor
final class ShownCues: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    private let output = AVPlayerItemLegibleOutput()
    private(set) var texts: [String] = []
    var latest: String? { texts.last }

    init(on item: AVPlayerItem) {
        super.init()
        output.setDelegate(self, queue: .main)
        item.add(output)
    }

    nonisolated func legibleOutput(
        _ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
        nativeSampleBuffers: [Any], forItemTime itemTime: CMTime
    ) {
        let shown = strings.map(\.string)
        MainActor.assumeIsolated { texts.append(contentsOf: shown) }
    }
}
