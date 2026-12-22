import Foundation
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxJellyfin
import ParallaxPlayback
@testable import ParallaxFeatures

@Suite("StartupBufferPolicy and PlayerAssetFactory — properties")
struct PlayerAssetFactoryProperties {
    private static func effective(_ target: Double?) -> Double { target ?? 3.0 }

    @Test("returns nil (engine default) when unmeasured or empty")
    func conservativeFallbacks() {
        #expect(StartupBufferPolicy.targetSeconds(link: nil, streamBitrateBitsPerSecond: 20_000_000, isTranscode: false) == nil)
        #expect(StartupBufferPolicy.targetSeconds(
            link: LinkQuality(rttSeconds: nil, throughputBitsPerSecond: nil),
            streamBitrateBitsPerSecond: 20_000_000,
            isTranscode: false
        ) == nil)
    }

    @Test("maps the 5-tier dynamic scale table across direct play and transcode, including exact boundaries and partial-metric caps")
    func scaleTableTiersAndBoundaries() {
        let bitrate = 20_000_000.0 // 20 Mbps stream

        // Tier 0 inclusive boundaries: RTT == 8 ms & headroom == 6.0x -> 0.5 s direct / 1.5 s transcode.
        let tier0Edge = LinkQuality(rttSeconds: 0.008, throughputBitsPerSecond: 120_000_000)
        #expect(StartupBufferPolicy.targetSeconds(link: tier0Edge, streamBitrateBitsPerSecond: bitrate, isTranscode: false) == 0.5)
        #expect(StartupBufferPolicy.targetSeconds(link: tier0Edge, streamBitrateBitsPerSecond: bitrate, isTranscode: true) == 1.5)

        // Crossing 8 ms or dropping below 6.0x steps cleanly to Tier 1 (0.75 s / 2.0 s).
        let justOver8ms = LinkQuality(rttSeconds: 0.0081, throughputBitsPerSecond: 200_000_000)
        #expect(StartupBufferPolicy.targetSeconds(link: justOver8ms, streamBitrateBitsPerSecond: bitrate, isTranscode: false) == 0.75)
        let justUnder6x = LinkQuality(rttSeconds: 0.004, throughputBitsPerSecond: 118_000_000)
        #expect(StartupBufferPolicy.targetSeconds(link: justUnder6x, streamBitrateBitsPerSecond: bitrate, isTranscode: false) == 0.75)
        #expect(StartupBufferPolicy.targetSeconds(link: justUnder6x, streamBitrateBitsPerSecond: bitrate, isTranscode: true) == 2.0)

        // Tier 2: RTT <= 45 ms & headroom >= 2.5x -> 1.25 s direct / 2.5 s transcode.
        let tier2 = LinkQuality(rttSeconds: 0.035, throughputBitsPerSecond: 55_000_000)
        #expect(StartupBufferPolicy.targetSeconds(link: tier2, streamBitrateBitsPerSecond: bitrate, isTranscode: false) == 1.25)
        #expect(StartupBufferPolicy.targetSeconds(link: tier2, streamBitrateBitsPerSecond: bitrate, isTranscode: true) == 2.5)

        // Tier 3: RTT <= 90 ms & headroom >= 1.5x -> 2.0 s direct / nil (3.0 s) transcode.
        let tier3 = LinkQuality(rttSeconds: 0.070, throughputBitsPerSecond: 35_000_000)
        #expect(StartupBufferPolicy.targetSeconds(link: tier3, streamBitrateBitsPerSecond: bitrate, isTranscode: false) == 2.0)
        #expect(StartupBufferPolicy.targetSeconds(link: tier3, streamBitrateBitsPerSecond: bitrate, isTranscode: true) == nil)

        // Tier 4: RTT > 90 ms or headroom < 1.5x -> nil (3.0 s) for both.
        let slowRTT = LinkQuality(rttSeconds: 0.120, throughputBitsPerSecond: 300_000_000)
        #expect(StartupBufferPolicy.targetSeconds(link: slowRTT, streamBitrateBitsPerSecond: bitrate, isTranscode: false) == nil)
        let tightHeadroom = LinkQuality(rttSeconds: 0.002, throughputBitsPerSecond: 25_000_000)
        #expect(StartupBufferPolicy.targetSeconds(link: tightHeadroom, streamBitrateBitsPerSecond: bitrate, isTranscode: false) == nil)

        // Symmetry: missing throughput OR missing RTT both cap at Tier 1 (0.75 s / 2.0 s);
        // 0.5 s only unlocks when both low RTT and high headroom are confirmed.
        let rttOnly = LinkQuality(rttSeconds: 0.002, throughputBitsPerSecond: nil)
        #expect(StartupBufferPolicy.targetSeconds(link: rttOnly, streamBitrateBitsPerSecond: bitrate, isTranscode: false) == 0.75)
        #expect(StartupBufferPolicy.targetSeconds(link: rttOnly, streamBitrateBitsPerSecond: bitrate, isTranscode: true) == 2.0)

        let throughputOnly = LinkQuality(rttSeconds: nil, throughputBitsPerSecond: 500_000_000)
        #expect(StartupBufferPolicy.targetSeconds(link: throughputOnly, streamBitrateBitsPerSecond: bitrate, isTranscode: false) == 0.75)
        #expect(StartupBufferPolicy.targetSeconds(link: throughputOnly, streamBitrateBitsPerSecond: bitrate, isTranscode: true) == 2.0)
    }

    @Test("is monotonic in RTT, throughput, and stream bitrate; transcode >= direct play; always in [0.5, 3.0]")
    func monotonicityAndBoundsProperties() {
        var rng = SeededGenerator(seed: 0x57A8_7B0F)
        for _ in 0..<250 {
            let rttA = Double.random(in: 0.001...0.200, using: &rng)
            let rttB = Double.random(in: 0.001...0.200, using: &rng)
            let rttLo = min(rttA, rttB)
            let rttHi = max(rttA, rttB)

            let bpsA = Double.random(in: 5_000_000...800_000_000, using: &rng)
            let bpsB = Double.random(in: 5_000_000...800_000_000, using: &rng)
            let bpsLo = min(bpsA, bpsB)
            let bpsHi = max(bpsA, bpsB)

            let brA = Double.random(in: 2_000_000...100_000_000, using: &rng)
            let brB = Double.random(in: 2_000_000...100_000_000, using: &rng)
            let brLo = min(brA, brB)
            let brHi = max(brA, brB)

            for isTranscode in [false, true] {
                let lowRTT = StartupBufferPolicy.targetSeconds(
                    link: LinkQuality(rttSeconds: rttLo, throughputBitsPerSecond: bpsHi),
                    streamBitrateBitsPerSecond: brLo,
                    isTranscode: isTranscode
                )
                let highRTT = StartupBufferPolicy.targetSeconds(
                    link: LinkQuality(rttSeconds: rttHi, throughputBitsPerSecond: bpsHi),
                    streamBitrateBitsPerSecond: brLo,
                    isTranscode: isTranscode
                )
                #expect(Self.effective(lowRTT) <= Self.effective(highRTT))

                let lowBPS = StartupBufferPolicy.targetSeconds(
                    link: LinkQuality(rttSeconds: rttLo, throughputBitsPerSecond: bpsLo),
                    streamBitrateBitsPerSecond: brLo,
                    isTranscode: isTranscode
                )
                #expect(Self.effective(lowRTT) <= Self.effective(lowBPS))

                let highBR = StartupBufferPolicy.targetSeconds(
                    link: LinkQuality(rttSeconds: rttLo, throughputBitsPerSecond: bpsHi),
                    streamBitrateBitsPerSecond: brHi,
                    isTranscode: isTranscode
                )
                #expect(Self.effective(lowRTT) <= Self.effective(highBR))

                if let value = lowRTT {
                    #expect(value >= 0.5 && value <= 3.0)
                }
            }

            let direct = StartupBufferPolicy.targetSeconds(
                link: LinkQuality(rttSeconds: rttLo, throughputBitsPerSecond: bpsHi),
                streamBitrateBitsPerSecond: brLo,
                isTranscode: false
            )
            let transcode = StartupBufferPolicy.targetSeconds(
                link: LinkQuality(rttSeconds: rttLo, throughputBitsPerSecond: bpsHi),
                streamBitrateBitsPerSecond: brLo,
                isTranscode: true
            )
            #expect(Self.effective(transcode) >= Self.effective(direct))
        }
    }

    @MainActor
    @Test("PlayerAssetFactory combines video + audio bitrates, ignores audio-only bitrate when video bitrate is missing, and restricts displayHint to direct play")
    func assetFactoryAppliesLinkQualityAndDisplayHint() {
        let videoStream = MediaStreamInfo(
            index: 0,
            kind: .video,
            displayTitle: nil,
            language: nil,
            codec: "hevc",
            channels: nil,
            isExternal: false,
            isForced: false,
            isDefault: true,
            width: 3840,
            height: 2160,
            videoRange: "HDR",
            videoRangeType: "HDR10",
            bitRate: 45_000_000,
            frameRate: 23.976
        )
        let audioStream = MediaStreamInfo(
            index: 1,
            kind: .audio,
            displayTitle: nil,
            language: "en",
            codec: "eac3",
            channels: 6,
            isExternal: false,
            isForced: false,
            isDefault: true,
            bitRate: 5_000_000
        )

        let direct = ResolvedPlayback(
            itemID: "i1",
            url: URL(string: "https://media.example.com/Videos/1/stream.mp4")!,
            method: .directPlay,
            container: .mp4,
            videoCodec: .hevc,
            audioCodec: .eac3,
            mediaSourceID: "m1",
            playSessionID: "s1",
            runtime: nil,
            startTime: nil,
            mediaStreams: [videoStream, audioStream],
            defaultAudioStreamIndex: 1
        )
        // 350 Mbps / (45 + 5 = 50 Mbps) = 7x -> Tier 0 (0.5 s).
        let fastLink = LinkQuality(rttSeconds: 0.004, throughputBitsPerSecond: 350_000_000)
        let fastAsset = PlayerAssetFactory.asset(for: direct, linkQuality: fastLink)
        #expect(fastAsset.preferredStartupBufferSeconds == 0.5)
        #expect(fastAsset.displayHint == PlayableAsset.DisplayCriteriaHint(refreshRate: 23.976, dynamicRange: .hdr10))

        // Audio bitrate counts: 280 Mbps / 45 Mbps alone would be 6.2x (Tier 0),
        // but with +5 Mbps audio (50 Mbps total) it is 5.6x -> Tier 1 (0.75 s).
        let audioBoundaryLink = LinkQuality(rttSeconds: 0.004, throughputBitsPerSecond: 280_000_000)
        #expect(PlayerAssetFactory.asset(for: direct, linkQuality: audioBoundaryLink).preferredStartupBufferSeconds == 0.75)

        // Missing video bitrate must NOT fall back to audio-only bitrate (384 kbps):
        // on a 15 Mbps link, 15 / 50 Mbps fallback = 0.3x -> nil (3.0 s), not 0.5 s.
        let videoNoBitrate = MediaStreamInfo(
            index: 0, kind: .video, displayTitle: nil, language: nil, codec: "hevc",
            channels: nil, isExternal: false, isForced: false, isDefault: true,
            bitRate: nil, frameRate: 23.976
        )
        let smallAudio = MediaStreamInfo(
            index: 1, kind: .audio, displayTitle: nil, language: "en", codec: "aac",
            channels: 2, isExternal: false, isForced: false, isDefault: true, bitRate: 384_000
        )
        let missingVideoRate = ResolvedPlayback(
            itemID: "i2",
            url: URL(string: "http://192.168.1.42:8096/Videos/2/stream.mp4")!,
            method: .directPlay,
            container: .mp4,
            videoCodec: .hevc,
            audioCodec: .aac,
            mediaSourceID: "m2",
            playSessionID: "s2",
            runtime: nil,
            startTime: nil,
            mediaStreams: [videoNoBitrate, smallAudio],
            defaultAudioStreamIndex: 1
        )
        let slowLink = LinkQuality(rttSeconds: 0.005, throughputBitsPerSecond: 15_000_000)
        #expect(PlayerAssetFactory.asset(for: missingVideoRate, linkQuality: slowLink).preferredStartupBufferSeconds == nil)

        let transcode = ResolvedPlayback(
            itemID: "i1",
            url: URL(string: "http://192.168.1.42:8096/Videos/1/master.m3u8")!,
            method: .transcode,
            container: .mp4,
            videoCodec: .hevc,
            audioCodec: .aac,
            mediaSourceID: "m1",
            playSessionID: "s3",
            runtime: nil,
            startTime: nil,
            mediaStreams: [videoStream, audioStream],
            defaultAudioStreamIndex: 1
        )
        let transcodeAsset = PlayerAssetFactory.asset(for: transcode, linkQuality: fastLink)
        #expect(transcodeAsset.preferredStartupBufferSeconds == 1.5)
        #expect(transcodeAsset.displayHint == nil)
    }
}
