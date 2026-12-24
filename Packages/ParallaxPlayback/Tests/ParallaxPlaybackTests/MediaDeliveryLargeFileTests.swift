import AVFoundation
import Foundation
import Synchronization
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport

/// A delivery of a file too large to read whole, and of reads that stick or fail once it plays.
@Suite("MediaDelivery — a large file, and reads that stick or fail", .serialized, .timeLimit(.minutes(1)))
struct MediaDeliveryLargeFileTests {

    /// Sampled until no stretch of 8 MB is left unread, and on a share slow enough that the time
    /// for sampling is up once the demuxer first reads, which then samples only where a
    /// segment would be larger than 256 MB.
    @MainActor
    @Test("a file over 256 MB starts playing before all its keyframes are listed", arguments: [false, true])
    func largeFileStartsBeforeItsKeyframesAreListed(timeRunsOut: Bool) async throws {
        let reader = try PaddedRecording()
        let clock = TestClock()
        let opening = Task { try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: clock) }
        if timeRunsOut {
            // The probe's look, then the demuxer's first.
            await reader.awaitReads(2)
            clock.advance(by: .milliseconds(2500))
        }
        let file = try await opening.value
        let readToOpen = reader.bytesRead
        let segments = try await file.segmentSeconds(of: "v.m3u8")
        let played = try await PlayedFile(file)
        let fromStart = await played.framesShown(for: .seconds(3))
        let afterSeek = await played.framesShown(from: 40.5, for: .seconds(2))
        await played.stop()

        #expect(reader.size > 256 << 20)
        #expect(readToOpen < reader.size / (timeRunsOut ? 3 : 1), "\(readToOpen >> 20) MB of \(reader.size >> 20) MB read to open")
        // Thirty keyframes two seconds apart, half of them 2 MB apart.
        #expect(segments.count < 30, "\(segments)")
        #expect(abs(segments.reduce(0, +) - 60) < 0.1, "\(segments)")
        #expect(fromStart.count > 48, "\(fromStart)")
        #expect(fromStart.first?.number == 0)
        #expect(fromStart.filter { !$0.isTheSourceFrameForItsTime }.isEmpty, "\(fromStart)")
        #expect(afterSeek.first?.number == 972, "\(afterSeek)")
        #expect(afterSeek.filter { !$0.isTheSourceFrameForItsTime }.isEmpty, "\(afterSeek)")
    }

    /// The probe and the demuxer read the file's two ends. Only a sample starts between them,
    /// and a file sampled one read at a time never has two of those waiting.
    @Test("a file over 256 MB is sampled for its keyframes with several reads at once")
    func largeFileIsSampledWithReadsThatOverlap() async throws {
        let reader = try PaddedRecording()
        reader.wedgeReads(startingIn: 20 << 20..<250 << 20)
        let opening = Task { try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: TestClock()) }

        await untilSettled { reader.wedgedReadCount >= 4 }
        let together = reader.wedgedReadCount
        reader.release()
        let file = try await opening.value
        let segments = try await file.segmentSeconds(of: "v.m3u8")
        await file.stop()

        #expect(together >= 4)
        #expect(abs(segments.reduce(0, +) - 60) < 0.1, "\(segments)")
    }

    /// Sixty seconds padded to 120 MB, with no index. Reads that start in its middle wait, so
    /// those on their way at once pile up there.
    @Test("a file with no index, read whole for its keyframes, has several reads of the share on their way at once")
    func fileReadWholeIsReadAheadOf() async throws {
        let reader = try PaddedRecording(
            transportStream: BridgeFixture.data("numbered-mp2-long-gop.ts"), packetSize: 188, padding: .halves(170, 170))
        try #require(reader.size < 256 << 20)
        reader.wedgeReads(startingIn: 40 << 20..<100 << 20)
        let opening = Task { try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: TestClock()) }

        await untilSettled { reader.wedgedReadCount >= 4 }
        let together = reader.wedgedReadCount
        reader.release()
        let file = try await opening.value
        await file.stop()

        #expect(together >= 4)
    }

    /// A segment's read asks for the 2 MB after the one it is reading as it starts on it, and no
    /// more: a read dropped at a seek leaves at most that much behind. `v-2` is 16 MB of the file.
    @Test("a segment's read asks the share for 2 MB at a time from its first request, in order, and has one request out at a time")
    func segmentIsReadTwoMegabytesAtATime() async throws {
        let reader = try PaddedRecording()
        let file = try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: TestClock())
        let readsToOpen = reader.requests.count
        _ = try await file.bytes("v-2.m4s")
        let requests = reader.requests.dropFirst(readsToOpen)
        await file.stop()
        let asked = requests.map(\.asked)

        #expect(asked.count > 4, "\(asked)")
        #expect(asked.allSatisfy { $0.count == 2 << 20 }, "\(asked)")
        #expect(zip(asked, asked.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound }, "\(asked)")
        #expect(requests.allSatisfy { $0.besideOthers.isEmpty }, "\(requests)")
    }

    /// The session keeps the 64 MB of the file it read last. `v-2` is 16 MB of the file, and each
    /// segment after it in the first half as much again. The first read can leave a read ahead
    /// still on its way, so a read again at once is judged by the bytes it asks for, not a count.
    @Test("a segment read again at once is not read from the share again, and one read again after 64 MB more of the file is")
    func blocksReadLongAgoAreReadAgain() async throws {
        let reader = try PaddedRecording()
        let file = try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: TestClock())
        let readsToOpen = reader.requests.count
        let segment = try await file.bytes("v-2.m4s")
        let afterFirst = reader.bytesRead
        let firstAsked = reader.requests.dropFirst(readsToOpen).map(\.asked)

        let readsBeforeAtOnce = reader.requests.count
        let atOnce = try await file.bytes("v-2.m4s")
        let askedAtOnce = reader.requests.dropFirst(readsBeforeAtOnce).map(\.asked)
        var index = 3
        while reader.bytesRead - afterFirst < 80 << 20 {
            _ = try await file.bytes("v-\(index).m4s")
            index += 1
        }
        let beforeAgain = reader.bytesRead
        let later = try await file.bytes("v-2.m4s")
        let readLater = reader.bytesRead - beforeAgain
        await file.stop()

        #expect(atOnce == segment && later == segment)
        #expect(askedAtOnce.allSatisfy { again in firstAsked.allSatisfy { $0.overlaps(again) == false } }, "\(askedAtOnce)")
        #expect(readLater >= 8 << 20, "\(readLater >> 20) MB read for v-2 after \(index - 3) more segments")
    }

    /// A span's audio and its video are read from the same stretch of the file, each by a
    /// demuxer of its own. The audio's read is held where it reaches the video's first bytes, and
    /// the video's read then wants them too: a second request for them would be held as well.
    @Test("a video and an audio segment read at once ask the share for each byte once, the second waiting on the first's request")
    func segmentsReadAtOnceShareTheirRequests() async throws {
        let videoStart = try await Self.firstRequest(fetching: "v-2.m4s", from: PaddedRecording()).lowerBound
        let reader = try PaddedRecording()
        let file = try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: TestClock())
        let readsToOpen = reader.requests.count
        reader.wedgeReads(reachingPast: videoStart)
        let audio = Task { try await file.bytes("a0-2.m4s") }
        await reader.awaitWedgedRead()
        let video = Task { try await file.bytes("v-2.m4s") }
        // The video's read waits without a sign. A request of its own would be held beside the audio's.
        _ = try await pollUntil({ reader.wedgedReadCount > 1 }, timeout: .seconds(1))
        reader.release()
        _ = try await (audio.value, video.value)
        await file.stop()
        let requests = reader.requests.dropFirst(readsToOpen)

        #expect(requests.contains { $0.asked.contains(videoStart) })
        #expect(requests.allSatisfy { request in !request.besideOthers.contains { $0.overlaps(request.asked) } },
                "\(requests)")
    }

    @Test("stopping a bridged delivery while a read is stuck returns within 2 s, and stopping it again does nothing")
    func stopWhileAReadIsStuck() async throws {
        let clock = TestClock()
        let reader = try PaddedRecording()
        let file = try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: clock)
        let segments = try await file.segmentSeconds(of: "v.m3u8")
        reader.wedgeReads()
        let fetch = Task { try? await file.bytes("v-\(segments.count / 2).m4s") }
        await reader.awaitWedgedRead()

        let stop = Task { await file.stop() }
        try await clock.waitForSleep(dueIn: .seconds(2))
        clock.advance(by: .seconds(2))
        await stop.value
        await file.stop()

        #expect(clock.pendingSleeps.isEmpty, "\(clock.pendingSleeps)")
        fetch.cancel()
        reader.release()
    }

    /// A read that fails before the segment's first fragment is ready, and one that fails after
    /// it was sent. A segment there is 16 MB of the file, and its first second 8 MB.
    @Test("when a segment's read fails partway, AVPlayer gets a response it cannot mistake for a whole segment",
          arguments: [(4 << 20, "HTTP/1.1 500 Internal Server Error"), (12 << 20, "HTTP/1.1 200 OK")])
    func segmentReadFailingPartway(failingAfter bytes: Int, startsAs status: String) async throws {
        let reader = try PaddedRecording()
        let file = try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: TestClock())
        // The first segment past the opening read, in the part of the file 16 MB a keyframe.
        let path = "v-2.m4s"
        let whole = try await file.bytes(path)
        await file.stop()

        let failing = try PaddedRecording()
        let delivery = try await DeliveredFile.start(reading: failing, named: "recording.ts", clock: TestClock())
        failing.failReads(after: bytes)
        let url = delivery.url(of: path)
        let request = "GET \(url.path) HTTP/1.1\r\nHost: \(url.host() ?? "")\r\nConnection: close\r\n\r\n"
        let client = try SocketClient(url)
        client.send(request)
        let response = await client.receive(timeout: .seconds(30)).data
        await delivery.stop()

        let head = String(decoding: response.prefix(while: { $0 != 0x0D }), as: UTF8.self)
        #expect(head == status)
        #expect(response.count < whole.count, "\(response.count) bytes of a \(whole.count)-byte segment")
        #expect(!response.suffix(5).elementsEqual(Data("0\r\n\r\n".utf8)), "the response ended as a whole one")
    }
    /// What a fresh delivery of `reader` reads to serve `path`: how many bytes, and how far into
    /// the file.
    private static func reads(fetching path: String, from reader: PaddedRecording) async throws -> (bytes: Int, furthest: Int) {
        let file = try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: TestClock())
        let before = reader.bytesRead
        _ = reader.takeFurthest()
        _ = try await file.bytes(path)
        let read = (reader.bytesRead - before, reader.takeFurthest())
        await file.stop()
        return read
    }

    /// What a fresh delivery of `reader` first asks the share for to serve `path`.
    private static func firstRequest(fetching path: String, from reader: PaddedRecording) async throws -> Range<Int> {
        let file = try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: TestClock())
        let readsToOpen = reader.requests.count
        _ = try await file.bytes(path)
        await file.stop()
        return try #require(reader.requests.dropFirst(readsToOpen).first).asked
    }

    /// A delivery of the padded recording whose reads past the last `held` bytes of `v-2` wait, and a
    /// client asking for that segment.
    private static func segmentRequest(holdingItsLast held: Int) async throws -> (DeliveredFile, PaddedRecording, SocketClient) {
        let end = try await reads(fetching: "v-2.m4s", from: PaddedRecording()).furthest
        let reader = try PaddedRecording()
        let file = try await DeliveredFile.start(reading: reader, named: "recording.ts", clock: TestClock())
        reader.wedgeReads(reachingPast: end - held)
        let url = file.url(of: "v-2.m4s")
        let client = try SocketClient(url)
        client.send("GET \(url.path) HTTP/1.1\r\nHost: x\r\n\r\n")
        return (file, reader, client)
    }

    private static func hasAFragment(_ data: Data) -> Bool { WireResponse.all(in: data).first?.chunks.isEmpty == false }

    /// `v-2` is 16 MB of the file, and a fragment holds a second of it.
    @Test("the first fragment of a segment is handed over before the segment's last packet is read")
    func firstFragmentComesBeforeTheSegmentIsRead() async throws {
        let (file, reader, client) = try await Self.segmentRequest(holdingItsLast: 4 << 20)
        let received = await client.receive(timeout: .seconds(10), until: Self.hasAFragment)
        reader.release()
        await file.stop()

        #expect(Self.hasAFragment(received.data), "no fragment came before the segment's last 4 MB were read")
    }

    @Test("a segment read cancelled after its first fragment fetches at most one more read, and returns")
    func cancelledSegmentStopsItsRead() async throws {
        let (file, reader, client) = try await Self.segmentRequest(holdingItsLast: 6 << 20)
        try #require(Self.hasAFragment(await client.receive(timeout: .seconds(10), until: Self.hasAFragment).data))
        await reader.awaitWedgedRead()
        client.closeSending()
        try #require(await client.receive(timeout: .seconds(5)).closed)
        let readsWhenLetGo = reader.readsStarted
        reader.release()
        await file.stop()

        #expect(reader.readsStarted <= readsWhenLetGo + 1, "\(reader.readsStarted - readsWhenLetGo) reads after the client went")
    }

    /// Sixty numbered seconds with a keyframe every ten and MP2 audio, which is converted, padded
    /// to 20 MB a keyframe. A span's audio and its video come from the same stretch of the file.
    @Test("a converted audio segment reads half a second ahead of its span, not the whole span before it")
    func convertedAudioReadsLittleBeforeItsSpan() async throws {
        func recording() throws -> PaddedRecording {
            try PaddedRecording(transportStream: BridgeFixture.data("numbered-mp2-long-gop.ts"), packetSize: 188, padding: .halves(170, 170))
        }
        let video = try await Self.reads(fetching: "v-2.m4s", from: recording()).bytes
        let audio = try await Self.reads(fetching: "a0-2.m4s", from: recording()).bytes

        #expect(audio < video + video / 2, "\(audio >> 20) MB read for the audio, \(video >> 20) MB for the video")
    }
}
