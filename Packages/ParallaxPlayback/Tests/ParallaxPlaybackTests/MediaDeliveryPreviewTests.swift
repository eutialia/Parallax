import CoreGraphics
import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxPlayback
import Testing

/// Preview frames delivered by `MediaDelivery` for bridged containers and direct-play MP4 files.
@Suite("MediaDelivery — scrub preview frames", .timeLimit(.minutes(2)))
struct MediaDeliveryPreviewTests {
    /// A device that plays AAC alone, so MP4s with AC-3 or DTS go through the bridge, while
    /// H.264+AAC MP4s are served directly.
    private static let aacOnly = AVPlayerSupport(
        containers: [.mp4, .mov, .hls], videoCodecs: Set(VideoCodec.allCases), audioCodecs: [.aac],
        decodesH264High10: true)

    @Test("MediaDelivery produces an accurate preview frame for every bridged container family, HDR video, rotated video, anamorphic video, and a late-start file whose first picture is after zero", .tags(.needsVideoEncoder))
    func bridgedContainersGiveAccuratePreviewFrames() async throws {
        // Numbered fixtures run at 24 fps with a keyframe every 48 frames (2 s).
        // 1. MKV (60 s): target 30 s -> frame 720 (30 * 24).
        do {
            let delivered = try await DeliveredFile.start("numbered-h264-silent")
            defer { Task { await delivered.stop() } }
            #expect(delivered.delivery.facts.bridgedBecause != nil)
            let ratio = try #require(delivered.delivery.picture).aspectRatio
            #expect(abs(ratio - 160.0 / 90.0) < 0.02)
            let image = try #require(await delivered.delivery.previewFrame(at: .seconds(30)))
            let pixels = try PreviewPixels(image)
            #expect(pixels.number == 720, "\(pixels.levels)")
            // Bucket stability: 30 s and 31 s share keyframe 30 s.
            #expect(delivered.delivery.previewBucket(for: .seconds(30)) == delivered.delivery.previewBucket(for: .seconds(31)))
            #expect(delivered.delivery.previewBucket(for: .seconds(30)) != delivered.delivery.previewBucket(for: .seconds(32)))
        }

        // 2. Unindexed TS (60 s): target 20 s -> keyframe near 20 s (frame 480).
        do {
            let delivered = try await DeliveredFile.start("numbered-h264-ac3.ts")
            defer { Task { await delivered.stop() } }
            #expect(delivered.delivery.facts.bridgedBecause != nil)
            let image = try #require(await delivered.delivery.previewFrame(at: .seconds(20)))
            let pixels = try PreviewPixels(image)
            let frame = try #require(pixels.number)
            #expect(abs(frame - 480) <= 48, "expected frame near 480, got \(frame)")
        }

        // 3. AVI (12 s): keyframes at 0, 2, 4, 5.333 s (frame 128), 7.333 s -> target 6 s lands on 128.
        do {
            let delivered = try await DeliveredFile.start("numbered-mpeg4.avi")
            defer { Task { await delivered.stop() } }
            #expect(delivered.delivery.facts.bridgedBecause != nil)
            let image = try #require(await delivered.delivery.previewFrame(at: .seconds(6)))
            let pixels = try PreviewPixels(image)
            #expect(pixels.number == 128, "\(pixels.levels)")
        }

        // 4. HDR PQ MKV: tone-mapped to SDR, reference white near 3/4 SDR white (184...192).
        do {
            let delivered = try await DeliveredFile.start("numbered-hdr-pq")
            defer { Task { await delivered.stop() } }
            let image = try #require(await delivered.delivery.previewFrame(at: .seconds(4)))
            let pixels = try PreviewPixels(image)
            #expect(!pixels.isHDR)
            #expect(pixels.number == 96, "\(pixels.levels)")
            let lit = pixels.levels.enumerated().filter { 96 & (1 << $0.offset) != 0 }.map(\.element)
            #expect(lit.allSatisfy { (180...196).contains($0) }, "\(lit)")
        }

        // 5. Rotated 90° video (forced through bridge by stripping H.264 direct play): upright portrait.
        do {
            let noH264 = AVPlayerSupport(
                containers: [.mp4, .mov, .hls], videoCodecs: [.hevc], audioCodecs: [.aac],
                decodesH264High10: false)
            let delivered = try await DeliveredFile.start("numbered-h264-rotated-90.mp4", support: noH264)
            defer { Task { await delivered.stop() } }
            #expect(delivered.delivery.facts.bridgedBecause != nil)
            let ratio = try #require(delivered.delivery.picture).aspectRatio
            #expect(abs(ratio - 90.0 / 160.0) < 0.02, "expected portrait aspect, got \(ratio)")
            let image = try #require(await delivered.delivery.previewFrame(at: .seconds(4)))
            let pixels = try PreviewPixels(image)
            #expect(pixels.size.width == 90 && pixels.size.height == 160, "\(pixels.size)")
            #expect(pixels.number(turnedQuarters: 1) == 96)
        }

        // 6. Anamorphic MKV (160×90 stored, 213×90 shown).
        do {
            let delivered = try await DeliveredFile.start("anamorphic")
            defer { Task { await delivered.stop() } }
            let ratio = try #require(delivered.delivery.picture).aspectRatio
            #expect(abs(ratio - 213.333 / 90.0) < 0.05, "expected anamorphic aspect, got \(ratio)")
            let image = try #require(await delivered.delivery.previewFrame(at: .zero))
            #expect(image.height == 90 && abs(image.width - 213) <= 1, "\((image.width, image.height))")
        }

        // 7. Late-start MKV (`numbered-h264-late-aac.mkv`): player time 0 is the first picture,
        // so asking for 4 s yields the frame 4 s after the first picture (96 frames later).
        do {
            let delivered = try await DeliveredFile.start("numbered-h264-late-aac")
            defer { Task { await delivered.stop() } }
            let first = try PreviewPixels(try #require(await delivered.delivery.previewFrame(at: .zero)))
            let later = try PreviewPixels(try #require(await delivered.delivery.previewFrame(at: .seconds(4))))
            let n0 = try #require(first.number)
            let n4 = try #require(later.number)
            #expect(n4 - n0 == 96, "expected +96 frames (4 s) from \(n0), got \(n4)")
        }
    }

    @Test("A bridged preview frame whose read the share stops answering is given up at its deadline, and the delivery still stops")
    func aStalledBridgedFrameIsGivenUpAtItsDeadline() async throws {
        // `four-audio-tracks` opens on blocks 0, 3 and 5; its keyframe at 1.5 s is in block 1.
        let reader = HoldingReader(
            try BridgeFixture.data("four-audio-tracks"), holdingReadsStartingIn: 262_144..<786_432)
        let clock = TestClock()
        let delivered = try await DeliveredFile.start(reading: reader, named: "four-audio-tracks", clock: clock)
        #expect(delivered.delivery.facts.bridgedBecause != nil)

        let frame = Task { await delivered.delivery.previewFrame(at: .seconds(1.5), within: .seconds(10)) }
        await reader.waitForHeldRead()
        try await clock.waitForSleep(dueIn: .seconds(10))
        clock.advance(by: .seconds(10))

        #expect(await frame.value == nil)
        await delivered.stop()
        await reader.release()
    }

    @Test("MediaDelivery produces an accurate preview frame for a direct-play MP4 and reports its upright aspect ratio from the file header before any scrub runs")
    func directPlayMP4GivesAccuratePreviewAndAspectRatio() async throws {
        // Direct-play standard MP4 (`numbered-h264-cover.mp4` is 160×90, 24 fps, keyframes every 2 s).
        do {
            let delivered = try await DeliveredFile.start("numbered-h264-cover.mp4")
            defer { Task { await delivered.stop() } }
            #expect(delivered.delivery.facts.bridgedBecause == nil)
            let ratio = try #require(delivered.delivery.picture).aspectRatio
            #expect(abs(ratio - 160.0 / 90.0) < 0.02, "expected 16:9 from tkhd, got \(ratio)")
            let frame0 = try PreviewPixels(try #require(await delivered.delivery.previewFrame(at: .zero)))
            let frame6 = try PreviewPixels(try #require(await delivered.delivery.previewFrame(at: .seconds(6))))
            #expect(frame0.number == 0, "\(frame0.levels)")
            let n6 = try #require(frame6.number)
            #expect(abs(n6 - 144) <= 48, "expected frame near 144 (6 s), got \(n6)")
            #expect(n6 != frame0.number)
        }

        // Direct-play rotated 90° MP4: tkhd reports portrait aspect ratio, image is upright portrait.
        do {
            let delivered = try await DeliveredFile.start("numbered-h264-rotated-90.mp4")
            defer { Task { await delivered.stop() } }
            #expect(delivered.delivery.facts.bridgedBecause == nil)
            let ratio = try #require(delivered.delivery.picture).aspectRatio
            #expect(abs(ratio - 90.0 / 160.0) < 0.02, "expected portrait aspect from rotated tkhd, got \(ratio)")
            let image = try #require(await delivered.delivery.previewFrame(at: .seconds(4)))
            let pixels = try PreviewPixels(image)
            #expect(pixels.size.width == 90 && pixels.size.height == 160, "\(pixels.size)")
            let number = try #require(pixels.number(turnedQuarters: 1))
            #expect(abs(number - 96) <= 48, "expected frame near 96 (4 s), got \(number)")
        }
    }
}

/// Reads the 16 binary squares a numbered fixture draws across its middle row.
private struct PreviewPixels {
    let size: (width: Int, height: Int)
    let isHDR: Bool
    private let rgba: [UInt8]

    init(_ image: CGImage) throws {
        size = (image.width, image.height)
        isHDR = image.colorSpace.map(CGColorSpaceUsesITUR_2100TF) ?? false
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        try #require(drawn)
        rgba = pixels
    }

    func colour(x: Int, y: Int) -> (Int, Int, Int) {
        let at = (y * size.width + x) * 4
        return (Int(rgba[at]), Int(rgba[at + 1]), Int(rgba[at + 2]))
    }

    var levels: [Int] {
        (0..<16).map { colour(x: $0 * 10 + 5, y: size.height / 2).1 }
    }

    var number: Int? {
        let l = levels
        guard l.allSatisfy({ $0 < 64 || $0 > 160 }) else { return nil }
        return l.enumerated().reduce(0) { $0 | ($1.element > 160 ? 1 << $1.offset : 0) }
    }

    func number(turnedQuarters quarters: Int) -> Int? {
        let (width, height) = size
        let l = (0..<16).map { square in
            let along = square * 10 + 5
            return switch quarters {
            case 1: colour(x: width / 2, y: height - 1 - along).1
            case 2: colour(x: width - 1 - along, y: height - 1 - height / 2).1
            case 3: colour(x: width - 1 - width / 2, y: along).1
            default: colour(x: along, y: height / 2).1
            }
        }
        guard l.allSatisfy({ $0 < 64 || $0 > 160 }) else { return nil }
        return l.enumerated().reduce(0) { $0 | ($1.element > 160 ? 1 << $1.offset : 0) }
    }
}
