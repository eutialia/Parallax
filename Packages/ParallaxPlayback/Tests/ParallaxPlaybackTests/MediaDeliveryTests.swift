import AVFoundation
import Foundation
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport

@Suite("MediaDelivery", .timeLimit(.minutes(1)))
struct MediaDeliveryTests {

    /// A reader whose `read` never returns, cancellation included: a share stuck in a native
    /// socket read.
    private struct HangingReader: RandomAccessReading {
        var fileSize: UInt64 { get async throws { 1_000_000 } }
        func read(offset: UInt64, length: Int) async throws -> Data {
            await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
            return Data()
        }
    }

    private static func mp4(brand: String) -> Data {
        ISOBMFFFixtures.mp4(brand: brand, traks: [
            ISOBMFFFixtures.trak(stsdEntries: ["avc1"], handler: "vide"),
            ISOBMFFFixtures.trak(stsdEntries: ["mp4a"], handler: "soun"),
        ])
    }

    @Test("a file's picture is the size it is stored at and the shape it is shown at, upright, whether AVPlayer opens the file or the bridge does", .tags(.needsVideoEncoder),
          arguments: [
            ("numbered-h264-silent", CGSize(width: 160, height: 90), 16.0 / 9),
            ("numbered-h264-cover.mp4", CGSize(width: 160, height: 90), 16.0 / 9),
            ("numbered-mpeg2.mpg", CGSize(width: 160, height: 90), 16.0 / 9),
            ("anamorphic", CGSize(width: 160, height: 90), 64.0 / 27),
            ("anamorphic.mp4", CGSize(width: 160, height: 90), 64.0 / 27),
            ("numbered-h264-rotated-90.mp4", CGSize(width: 90, height: 160), 9.0 / 16),
            ("numbered-h264-rotated-180.mp4", CGSize(width: 160, height: 90), 16.0 / 9),
            ("numbered-h264-rotated-270.mp4", CGSize(width: 90, height: 160), 9.0 / 16),
          ] as [(String, CGSize, Double)])
    func pictureShape(name: String, stored: CGSize, aspectRatio: Double) async throws {
        // The bridge delivers an MP4 to a device with no H.264 decoder.
        let noH264 = AVPlayerSupport(
            containers: [.mp4, .mov, .hls], videoCodecs: [.hevc], audioCodecs: [.aac], decodesH264High10: false)
        for support in [BridgeFixture.everyDecoder, noH264] {
            let file = try await DeliveredFile.start(name, support: support)
            let picture = try #require(file.delivery.picture)
            await file.stop()

            #expect(picture.stored == stored)
            #expect(abs(picture.aspectRatio - aspectRatio) < 0.0001, "\(picture)")
        }
    }

    @Test("a file AVPlayer plays is served whole at the delivery's URL, typed by its container", arguments: [
        (Self.mp4(brand: "isom"), "video/mp4"), (Self.mp4(brand: "qt  "), "video/quicktime"),
        // As an encoder writes one: High profile H.264 with B-pictures, and AAC.
        (try BridgeFixture.data("mp4-h264.mp4"), "video/mp4"),
        // HEVC 4:2:2 10-bit, as a camera records it: AVPlayer is handed it whatever its profile.
        (try BridgeFixture.data("numbered-hevc-422.mp4"), "video/mp4"),
    ])
    func directFileIsServed(bytes: Data, contentType: String) async throws {
        let delivery = try await MediaDelivery.start(
            reading: InMemoryRandomAccessReader(data: bytes), fileName: "clip.mp4",
            support: .baseline, clock: TestClock())

        let (body, response) = try await ephemeralHTTPSession().data(from: delivery.url)
        await delivery.stop()

        #expect(body == bytes)
        #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") == contentType)
    }

    private static func fixture(_ file: String) throws -> InMemoryRandomAccessReader {
        InMemoryRandomAccessReader(data: try BridgeFixture.data(file))
    }

    private static func text(at url: URL) async throws -> String {
        String(decoding: try await ephemeralHTTPSession().data(from: url).0, as: UTF8.self)
    }

    @Test("a Matroska file the bridge delivers is served as a playlist of its video and audio")
    func matroskaFileIsBridged() async throws {
        let delivery = try await MediaDelivery.start(
            reading: try Self.fixture("h264-mkvmerge"), fileName: "clip.mkv",
            support: .baseline, clock: TestClock())

        let master = try await Self.text(at: delivery.url)
        let video = try await Self.text(at: delivery.url.deletingLastPathComponent().appendingPathComponent("v.m3u8"))
        await delivery.stop()

        #expect(master.contains(#"CODECS="avc1.640014,mp4a.40.2,ac-3",RESOLUTION=160x90"#))
        #expect(video.split(separator: "\n").filter { $0.hasSuffix(".m4s") }
            == ["v-0.m4s", "v-1.m4s", "v-2.m4s", "v-3.m4s", "v-4.m4s", "v-5.m4s"])
    }

    @Test("a transport stream, of 188-byte packets or a disc's 192, is served as a playlist of its video and audio",
          arguments: ["ts-h264.ts", "m2ts-h264.m2ts"])
    func transportStreamIsBridged(file: String) async throws {
        let delivery = try await MediaDelivery.start(
            reading: try Self.fixture(file), fileName: "clip.bin",
            support: .baseline, clock: TestClock())

        let master = try await Self.text(at: delivery.url)
        await delivery.stop()

        #expect(master.contains(#"CODECS="avc1.640014,mp4a.40.2,ac-3",RESOLUTION=160x90"#))
    }

    @Test("an FLV and an AVI are served as a playlist of their video and audio", arguments: [
        ("flv-h264.flv", "avc1.640014,mp4a.40.2"), ("avi-h264.avi", "avc1.640014,ac-3"),
    ])
    func flashVideoAndAVIAreBridged(file: String, codecs: String) async throws {
        let delivery = try await MediaDelivery.start(
            reading: try Self.fixture(file), fileName: "clip.bin",
            support: .baseline, clock: TestClock())

        let master = try await Self.text(at: delivery.url)
        await delivery.stop()

        #expect(master.contains(#"CODECS="\#(codecs)",RESOLUTION=160x90"#))
    }

    @Test("an MP4 the bridge cannot mend fails with what AVPlayer would do wrong, named in one line", arguments: [
        ([ISOBMFFFixtures.avcVideoSampleEntry(spsNALs: [])], AVPlayerHazard.missingParameterSets),
        ([ISOBMFFFixtures.avcVideoSampleEntry(), ISOBMFFFixtures.avcVideoSampleEntry()], .multipleSampleDescriptions),
    ])
    func unmendedMP4ThrowsItsHazard(entries: [Data], hazard: AVPlayerHazard) async throws {
        let bytes = ISOBMFFFixtures.mp4(traks: [ISOBMFFFixtures.trakRaw(stsdEntries: entries, handler: "vide")])
        await #expect {
            _ = try await MediaDelivery.start(
                reading: InMemoryRandomAccessReader(data: bytes), fileName: "clip.mp4",
                support: .baseline, clock: TestClock())
        } throws: {
            $0 as? Unplayable == .directHazards([hazard]) && "\($0)" == "hazards: \(hazard)"
        }
    }

    @Test("a file the bridge cannot deliver fails with the bridge's reason", arguments: [
        ("refused-tta-audio", BridgeRefusal.noDeliverableAudio(names: ["tta"])),
        ("refused-dolby-vision-5", .videoCodec(name: "hevc Main 10, Dolby Vision profile 5")),
        ("refused-one-keyframe", .noCues), ("refused-no-duration", .noDuration),
    ])
    func refusedFileThrowsTheBridgesReason(name: String, reason: BridgeRefusal) async throws {
        let reader = try Self.fixture(name)
        await #expect(throws: Unplayable.refused(reason)) {
            _ = try await MediaDelivery.start(
                reading: reader, fileName: "clip.mkv", support: .baseline, clock: TestClock())
        }
    }

    /// A RealMedia file's index is its last chunks, and its header gives their place in four
    /// bytes at 56: a download cut short has none, and neither has a file ffmpeg wrote.
    @Test("a RealMedia file with no index is refused for having none")
    func realMediaWithNoIndexIsRefused() async throws {
        let whole = try BridgeFixture.data("numbered-rv20.rm")
        let index = whole[56..<60].reduce(0) { $0 << 8 | Int($1) }
        let cut = whole.prefix(56) + Data(count: 4) + whole[60..<index]
        await #expect(throws: Unplayable.refused(.noCues)) {
            _ = try await MediaDelivery.start(
                reading: InMemoryRandomAccessReader(data: cut), fileName: "clip.rm", support: .baseline, clock: TestClock())
        }
    }

    @Test("bytes that only start like Matroska are refused as unreadable, not reported as a failed read")
    func damagedMatroskaFileIsRefused() async {
        let matroska = Data([0x1A, 0x45, 0xDF, 0xA3] + Array(repeating: 0, count: 60))

        await #expect {
            _ = try await MediaDelivery.start(
                reading: InMemoryRandomAccessReader(data: matroska), fileName: "clip.mkv",
                support: .baseline, clock: TestClock())
        } throws: {
            if case Unplayable.refused(.unreadable) = $0 { true } else { false }
        }
    }

    @Test("a refusal reads as one line that names what the file holds", arguments: [
        ("refused-dolby-vision-5", "video: hevc Main 10, Dolby Vision profile 5"),
        ("refused-tta-audio", "audio: tta"),
        ("refused-one-keyframe", "no keyframe index"),
    ])
    func refusalReadsAsOneLine(name: String, line: String) async throws {
        let reader = try Self.fixture(name)
        await #expect {
            _ = try await MediaDelivery.start(
                reading: reader, fileName: "clip.mkv", support: .baseline, clock: TestClock())
        } throws: { "\($0)" == line }
    }

    @Test("a PQ file is refused with a reason where HDR does not show and bridged where it does, and HLG is bridged on both")
    func pqFileNeedsAnHDRDisplay() async throws {
        let reader = try Self.fixture("hdr-pq")
        await #expect {
            _ = try await MediaDelivery.start(
                reading: reader, fileName: "clip.mkv", support: .baseline, showsHDR: false, clock: TestClock())
        } throws: { "\($0)" == "video: PQ, and this display shows no HDR" }

        let delivery = try await MediaDelivery.start(
            reading: reader, fileName: "clip.mkv", support: .baseline, showsHDR: true, clock: TestClock())
        let master = try await Self.text(at: delivery.url)
        await delivery.stop()
        #expect(master.contains("VIDEO-RANGE=PQ"))

        // AVPlayer plays HLG where HDR does not show, measured on a Mac with an SDR display.
        let hlg = try await MediaDelivery.start(
            reading: try Self.fixture("hdr-hlg"), fileName: "clip.mkv", support: .baseline, showsHDR: false,
            clock: TestClock())
        let hlgMaster = try await Self.text(at: hlg.url)
        await hlg.stop()
        #expect(hlgMaster.contains("VIDEO-RANGE=HLG"))
    }

    private struct ShareGone: Error {}

    /// Serves the file until its `limit`th read, which throws, as does every read after it.
    private actor FailingReader: RandomAccessReading {
        private let backing: InMemoryRandomAccessReader
        private let limit: Int
        private(set) var reads = 0

        init(_ backing: InMemoryRandomAccessReader, failingFromRead limit: Int = .max) {
            self.backing = backing
            self.limit = limit
        }

        var fileSize: UInt64 { get async throws { try await backing.fileSize } }

        func read(offset: UInt64, length: Int) async throws -> Data {
            reads += 1
            if reads >= limit { throw ShareGone() }
            return try await backing.read(offset: offset, length: length)
        }
    }

    @Test("a share that goes away at any read while a Matroska file opens is a failed read, never a refused file")
    func shareLostWhileBridgingIsAFailedRead() async throws {
        let file = try Self.fixture("h264-mkvmerge")
        let counting = FailingReader(file)
        let delivery = try await MediaDelivery.start(
            reading: counting, fileName: "clip.mkv", support: .baseline, clock: TestClock())
        await delivery.stop()
        let readsToOpen = await counting.reads
        try #require(readsToOpen > 1)

        for failing in 1...readsToOpen {
            await #expect("read \(failing) of \(readsToOpen)") {
                let delivery = try await MediaDelivery.start(
                    reading: FailingReader(file, failingFromRead: failing), fileName: "clip.mkv",
                    support: .baseline, clock: TestClock())
                await delivery.stop()
            } throws: {
                guard case MediaDelivery.ProbeFailure.unreadable(let underlying) = $0 else { return false }
                return underlying is ShareGone
            }
        }
    }

    @Test("a wedged source is abandoned at the probe deadline")
    func wedgedSourceTimesOut() async throws {
        let clock = TestClock()
        let start = Task {
            try await MediaDelivery.start(
                reading: HangingReader(), fileName: "clip.mp4", support: .baseline, clock: clock)
        }
        try await clock.waitForSleep(dueIn: .seconds(4))
        clock.advance(by: .seconds(4))

        await #expect { _ = try await start.value } throws: {
            if case MediaDelivery.ProbeFailure.timedOut = $0 { true } else { false }
        }
    }

    @Test("an open cancelled while a read of the share hangs ends at once, as cancelled, and leaves no deadline running")
    func cancelledOpenEndsAtOnce() async throws {
        let clock = TestClock()
        let start = Task {
            try await MediaDelivery.start(
                reading: HangingReader(), fileName: "clip.mp4", support: .baseline, clock: clock)
        }
        try await clock.waitForSleep(dueIn: .seconds(4))
        start.cancel()

        await #expect(throws: CancellationError.self) { _ = try await start.value }
        try await requireEventually({ clock.pendingSleeps.isEmpty }, "a deadline still runs")
    }

    @Test("an open cancelled while its keyframes are listed stops the listing, and ends as cancelled")
    func cancelledListingStops() async throws {
        var (reader, middle) = try Self.recordingListedByReadingItAll()
        reader.wedgeReads(startingIn: middle)
        let start = Task { [reader] in
            try await MediaDelivery.start(
                reading: reader, fileName: "clip.ts", support: .baseline, clock: TestClock())
        }
        await reader.awaitWedgedRead()
        start.cancel()

        await #expect(throws: CancellationError.self) { _ = try await start.value }
        reader.release()
        // The listing has ended once nothing but this case holds the recording.
        while !isKnownUniquelyReferenced(&reader) { try await Task.sleep(for: .milliseconds(5)) }
        let listed = reader.requests.map(\.asked).filter { middle.contains($0.lowerBound) }
        #expect(listed.allSatisfy { $0.upperBound < middle.upperBound }, "\(listed)")
    }

    /// A transport stream stretched to 24 MB. It has no index, so its keyframes are listed by a read
    /// of all of it, and only that listing reads `middle`: the streams are described from the start
    /// of the file and its length is taken from the end.
    private static func recordingListedByReadingItAll() throws -> (PaddedRecording, middle: Range<Int>) {
        let recording = try PaddedRecording(
            transportStream: BridgeFixture.data("ts-h264.ts"), packetSize: 188, padding: .middleHalf(past: 24 << 20))
        return (recording, 4 << 20..<recording.size - (2 << 20))
    }

    @Test("a file whose keyframes take longer to list than the probe deadline still opens")
    func longKeyframeListingIsNotATimeout() async throws {
        let clock = TestClock()
        let (reader, middle) = try Self.recordingListedByReadingItAll()
        reader.wedgeReads(startingIn: middle)
        let start = Task {
            try await MediaDelivery.start(
                reading: reader, fileName: "clip.ts", support: .baseline, clock: clock)
        }
        await reader.awaitWedgedRead()
        try await clock.waitForSleep(dueIn: .seconds(4))
        // A read is asked for at most 4 MB ahead of the packets, so one 12 MB on comes after more of them.
        reader.release(holdingReadsIn: middle.lowerBound + (12 << 20)..<middle.upperBound)
        await reader.awaitWedgedRead()
        clock.advance(by: .seconds(4))
        try await clock.waitForSleep(dueIn: .seconds(4))
        reader.release()

        let delivery = try await start.value
        await delivery.stop()
    }

    @Test("a keyframe listing is abandoned once a probe deadline passes with nothing read")
    func stalledKeyframeListingTimesOut() async throws {
        let clock = TestClock()
        let (reader, middle) = try Self.recordingListedByReadingItAll()
        reader.wedgeReads(startingIn: middle)
        let start = Task {
            try await MediaDelivery.start(
                reading: reader, fileName: "clip.ts", support: .baseline, clock: clock)
        }
        await reader.awaitWedgedRead()
        // What it had fetched is still being listed, and a deadline that saw some of that starts again.
        let deadlines = Task {
            while true {
                try await clock.waitForSleep(dueIn: .seconds(4))
                clock.advance(by: .seconds(4))
            }
        }

        await #expect { _ = try await start.value } throws: {
            if case MediaDelivery.ProbeFailure.timedOut = $0 { true } else { false }
        }
        deadlines.cancel()
        reader.release()
    }

    @Test("a source that fails its reads surfaces the reader's own error, not a timeout")
    func unreadableSourceKeepsItsError() async {
        struct RefusingReader: RandomAccessReading {
            var fileSize: UInt64 { get async throws { throw POSIXError(.ENOENT) } }
            func read(offset: UInt64, length: Int) async throws -> Data { throw POSIXError(.ENOENT) }
        }

        await #expect {
            _ = try await MediaDelivery.start(
                reading: RefusingReader(), fileName: "clip.mp4", support: .baseline,
                clock: TestClock())
        } throws: {
            guard case MediaDelivery.ProbeFailure.unreadable(let underlying) = $0 else { return false }
            return (underlying as? POSIXError)?.code == .ENOENT
        }
    }

    /// A delivery of `file` to a device that decodes H.264 and HEVC, AAC, AC-3 and E-AC-3, its
    /// master playlist, and a player that is ready to play it.
    @MainActor
    private static func played(_ file: String) async throws -> (delivery: MediaDelivery, master: String, ready: ReadyPlayer) {
        let delivery = try await MediaDelivery.start(
            reading: try fixture(file), fileName: file, support: .baseline, clock: ContinuousClock())
        do {
            let master = try await text(at: delivery.url)
            return (delivery, master, try await ReadyPlayer(playing: delivery.url) { master })
        } catch {
            await delivery.stop()
            throw error
        }
    }

    @MainActor
    @Test("an MP4 whose audio AVPlayer cannot play is bridged, and plays with that audio converted to FLAC",
          arguments: ["numbered-h264-dts.mp4", "numbered-h264-dts-no-b.mp4"])
    func mp4WithUnplayableAudioIsBridged(file: String) async throws {
        let (delivery, master, ready) = try await Self.played(file)
        let shown = await ready.framesShown(for: .seconds(3))
        await delivery.stop()

        #expect(master.contains(#"CODECS="avc1.64000a,fLaC""#), "\(master)")
        #expect(shown.count > 48, "\(shown)")
        #expect(shown.first?.number == 0)
        #expect(shown.filter { !$0.isTheSourceFrameForItsTime }.isEmpty, "\(shown)")
        #expect(ready.player.currentItem?.error == nil)
    }

    @MainActor
    @Test("an MP4 whose video the device cannot decode is bridged, and plays converted to HEVC", .tags(.needsVideoEncoder), arguments: [
        // AV1 where there is no AV1 decoder, 10-bit H.264 where the H.264 decoder takes 8 bits
        // only, and H.264 4:2:2 as a camera records it. 10 bits become Main 10.
        ("numbered-av1.mp4", "hvc1.2.4.L30.B0"), ("numbered-h264-high10.mp4", "hvc1.2.4.L30.B0"),
        ("numbered-h264-422.mp4", "hvc1.1.6.L30.B0"),
    ])
    func mp4WithUndecodableVideoIsBridged(file: String, converted: String) async throws {
        let (delivery, master, ready) = try await Self.played(file)
        let shown = await ready.framesShown(for: .seconds(3))
        await delivery.stop()

        #expect(master.contains(#"CODECS="\#(converted),mp4a.40.2""#), "\(master)")
        #expect(shown.count > 48, "\(shown)")
        #expect(shown.first?.number == 0)
        #expect(shown.filter { !$0.isTheSourceFrameForItsTime }.isEmpty, "\(shown)")
        #expect(ready.player.currentItem?.error == nil)
    }

    /// HEVC under `hev1`, whose parameter sets AVPlayer takes only from the samples.
    @MainActor
    @Test("an MP4 that AVPlayer would play wrong is bridged, not handed to AVPlayer")
    func mp4WithAVPlayerHazardIsBridged() async throws {
        let (delivery, master, ready) = try await Self.played("numbered-hevc-hev1.mp4")
        let shown = await ready.framesShown(for: .seconds(3))
        await delivery.stop()

        #expect(master.hasPrefix("#EXTM3U"))
        #expect(master.contains(#"CODECS="hvc1.1.6.L30.90,mp4a.40.2""#), "\(master)")
        #expect(shown.count > 48, "\(shown)")
        #expect(shown.filter { !$0.isTheSourceFrameForItsTime }.isEmpty, "\(shown)")
    }

    /// Fifty numbered pictures a second, woven into 25 frames, the even picture on the top
    /// field, which holds the middle row.
    @MainActor
    @Test("an interlaced MP4 is bridged, and plays as a picture for each field", .tags(.needsVideoEncoder))
    func interlacedMP4IsBridged() async throws {
        let (delivery, master, ready) = try await Self.played("numbered-interlaced-h264.mp4")
        let shown = await ready.framesShown(for: .seconds(3))
        await delivery.stop()

        #expect(master.contains(#"CODECS="hvc1.1.6.L60.B0,mp4a.40.2""#), "\(master)")
        #expect(master.contains("FRAME-RATE=50.000"))
        #expect(shown.count > 100, "\(shown)")
        let misplaced = shown.filter {
            let picture = Int(($0.seconds * 50).rounded())
            return (picture.isMultiple(of: 2) ? $0.number : $0.numberAbove) != picture
        }
        #expect(misplaced.isEmpty, "\(misplaced)")
    }
}
