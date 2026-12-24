import Foundation
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxPlayback

/// What a delivery says became of the file, and what a bridged one says it has cost.
@Suite("MediaDelivery — what it says it did with the file", .timeLimit(.minutes(1)))
struct MediaDeliveryFactsTests {
    private typealias Stream = DeliveryFacts.Stream

    private func facts(_ file: String, support: AVPlayerSupport = BridgeFixture.everyDecoder) async throws -> DeliveryFacts {
        let delivered = try await DeliveredFile.start(file, support: support)
        let facts = delivered.delivery.facts
        await delivered.delivery.stop()
        return facts
    }

    @Test("an MP4 the device plays is served as stored, with each stream copied")
    func servedFile() async throws {
        #expect(try await facts("mp4-h264.mp4") == DeliveryFacts(bridgedBecause: nil, streams: [
            Stream(kind: .video, codec: "h264", handling: .copied),
            Stream(kind: .audio, codec: "aac", handling: .copied),
        ]))
    }

    @Test("a Matroska file is bridged for its container, with the streams AVPlayer decodes copied")
    func bridgedForItsContainer() async throws {
        let facts = try await facts("h264-ffmpeg")
        #expect(facts.bridgedBecause == .container(.mkv))
        #expect(facts.streams == [
            Stream(kind: .video, codec: "h264", handling: .copied),
            Stream(kind: .audio, codec: "aac", handling: .copied, audio: Stream.Audio(
                stream: 1, title: nil, language: nil, codec: "aac", profile: "LC", channels: 2)),
            Stream(kind: .audio, codec: "ac3", handling: .copied, audio: Stream.Audio(
                stream: 2, title: nil, language: nil, codec: "ac3", profile: nil, channels: 2)),
        ])
    }

    @Test("audio AVPlayer does not take in HLS is converted to FLAC")
    func convertedAudio() async throws {
        let audio = try #require(try await facts("numbered-clicks-wma").streams.last)
        #expect(audio.codec == "wmav2")
        #expect(audio.handling == .converted(to: "flac"))
    }

    @Test("video the device has no decoder for is converted to HEVC", .tags(.needsVideoEncoder))
    func convertedVideo() async throws {
        #expect(try await facts("numbered-av1", support: BridgeFixture.fewestDecoders).streams.first
            == Stream(kind: .video, codec: "av1", handling: .converted(to: "hevc")))
    }

    @Test("an audio track the bridge cannot deliver is listed as left out, after the ones it delivers")
    func leftOutAudio() async throws {
        let audio = Array(try await facts("aac-and-tta").streams.dropFirst())
        #expect(audio == [
            Stream(kind: .audio, codec: "aac", handling: .copied, audio: Stream.Audio(
                stream: 1, title: nil, language: nil, codec: "aac", profile: "LC", channels: 2)),
            Stream(kind: .audio, codec: "tta", handling: .leftOut, audio: Stream.Audio(
                stream: 2, title: nil, language: nil, codec: "tta", profile: nil, channels: 2)),
        ])
    }

    @Test("each audio track of a bridged file says its place in the file, its language, its codec and profile, its channels and its title")
    func audioTracksSayWhatTheyAre() async throws {
        let audio = try await facts("ac3-dts-51").streams.compactMap(\.audio)
        #expect(audio == [
            Stream.Audio(stream: 1, title: nil, language: nil, codec: "ac3", profile: nil, channels: 6),
            Stream.Audio(stream: 2, title: nil, language: nil, codec: "dts", profile: "DTS", channels: 6),
        ])
    }

    @Test("a served file reports no bridge activity")
    func servedFileHasNoBridgeActivity() async throws {
        let delivered = try await DeliveredFile.start("mp4-h264.mp4")
        #expect(await delivered.delivery.bridgeActivity() == nil)
        await delivered.delivery.stop()
    }

    @Test("opening a file over a timed share reports live metadata RTT and wire throughput on MediaDelivery")
    func timedOpenProducesLinkSample() async throws {
        struct TimedReader: RandomAccessReading {
            let data: Data
            let clock: TestClock

            var fileSize: UInt64 {
                get async throws {
                    clock.advance(by: .milliseconds(5))
                    return UInt64(data.count)
                }
            }

            func read(offset: UInt64, length: Int) async throws -> Data {
                clock.advance(by: .milliseconds(10))
                let start = Int(offset)
                guard start < data.count else { return Data() }
                return data.subdata(in: start..<min(start + length, data.count))
            }
        }

        let clock = TestClock()
        let fixture = try BridgeFixture.data("mp4-h264.mp4")
        let delivery = try await MediaDelivery.start(
            reading: TimedReader(data: fixture, clock: clock),
            fileName: "mp4-h264.mp4",
            support: BridgeFixture.everyDecoder,
            clock: clock
        )
        defer { Task { await delivery.stop() } }

        let sample = try #require(delivery.linkSample)
        // `fileSize` takes 5 ms (pure metadata RTT), distinct from the 10 ms read delay.
        #expect(sample.rttSeconds == 0.005)
        if fixture.count >= LinkSample.minimumThroughputBytes {
            #expect((sample.throughputBitsPerSecond ?? 0) > 0)
        }
    }

    @Test("a bridged file counts each request AVPlayer makes of it and the bytes it sent and read")
    func bridgeActivityCountsRequests() async throws {
        let delivered = try await DeliveredFile.start("h264-ffmpeg")
        let opened = try #require(await delivered.delivery.bridgeActivity())
        #expect(opened.requests == 0)
        #expect(opened.bytesServed == 0)
        #expect(opened.bytesRead > 0)

        let sent = try await delivered.bytes("v-init.mp4").count + delivered.bytes("v-0.m4s").count

        // The server records a request once its last byte is sent, which the fetch does not wait for.
        let delivery = delivered.delivery
        await untilSettled { await delivery.bridgeActivity()?.requests == 2 }
        let after = try #require(await delivery.bridgeActivity())
        #expect(after.requests == 2)
        #expect(after.bytesServed == sent)
        #expect(after.dropped == 0)
        #expect(after.worstFirstByte != nil)
        #expect(after.slowestConversion == nil)
        await delivered.delivery.stop()
    }
}
