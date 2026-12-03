import Foundation
import JellyfinAPI
import ParallaxCore
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxJellyfin

@Suite("What the device profile tells the server")
struct DeviceProfileProperties {
    private static func profiles(seed: UInt64) -> [(capabilities: DeviceCapabilities, profile: DeviceProfile)] {
        var random = SeededGenerator(seed: seed)
        return (0..<400).map { _ in
            let capabilities = Gen.capabilities(&random)
            return (capabilities, DeviceProfileTranslator.deviceProfile(from: capabilities))
        }
    }

    private static func csv(_ value: String?) -> [String] {
        (value ?? "").split(separator: ",").map(String.init)
    }

    private static func codec(_ name: String, in profile: DeviceProfile) -> CodecProfile? {
        profile.codecProfiles?.first { $0.codec == name && $0.type == .video }
    }

    private static func condition(_ property: ProfileConditionValue, of codec: CodecProfile?) -> ProfileCondition? {
        codec?.conditions?.first { $0.property == property }
    }

    private static func ranges(_ condition: ProfileCondition?) -> Set<String> {
        Set((condition?.value ?? "").split(separator: "|").map(String.init))
    }

    /// HLS is how a transcode is delivered, not a file the server could hand over as is. The lists
    /// are sorted so the profile is the same bytes on every launch.
    @Test("direct play is one video entry naming exactly the probed containers, less HLS, and the probed codecs, sorted")
    func directPlay() throws {
        for (capabilities, profile) in Self.profiles(seed: 0xD1E7) {
            let entries = profile.directPlayProfiles ?? []
            #expect(entries.count == 1)
            let entry = try #require(entries.first)
            #expect(entry.type == .video)
            let lists = [
                (Self.csv(entry.container), Set(capabilities.avPlayer.containers.subtracting([.hls]).map(\.rawValue))),
                (Self.csv(entry.videoCodec), Set(capabilities.avPlayer.videoCodecs.map(\.rawValue))),
                (Self.csv(entry.audioCodec), Set(capabilities.avPlayer.audioCodecs.map(\.rawValue))),
            ]
            for (sent, probed) in lists {
                #expect(sent == probed.sorted())
            }
        }
    }

    /// AVPlayer decodes HEVC only in fMP4, so a TS transcode black-screens it. The first codec is
    /// what the server encodes to, and Opus is never offered because HLS does not carry it.
    @Test("a transcode is one HLS fMP4 video stream of up to eight channels from two segments of two seconds, in Apple's HLS codecs the device plays, encode target first")
    func transcoding() throws {
        for (capabilities, profile) in Self.profiles(seed: 0x7C0D) {
            let entries = profile.transcodingProfiles ?? []
            #expect(entries.count == 1)
            let entry = try #require(entries.first)
            #expect(entry.protocol == .hls && entry.container == "mp4" && entry.type == .video && entry.context == .streaming)
            #expect(entry.maxAudioChannels == "8" && entry.minSegments == 2 && entry.segmentLength == 2
                && entry.enableSubtitlesInManifest == false)
            #expect(Self.csv(entry.videoCodec) == [VideoCodec.h264, .hevc, .av1]
                .filter(capabilities.avPlayer.videoCodecs.contains).map(\.rawValue))
            #expect(Self.csv(entry.audioCodec) == [AudioCodec.aac, .ac3, .eac3, .flac]
                .filter(capabilities.avPlayer.audioCodecs.contains).map(\.rawValue))
        }
    }

    /// High 4:2:2 and 4:4:4 are never probed, and a decoder handed one turns it into a black
    /// picture, so they transcode.
    @Test("H.264 plays the 8-bit 4:2:0 profiles, High 10 only where a 10-bit frame decoded, in SDR or Dolby Vision over SDR")
    func h264() throws {
        for (capabilities, profile) in Self.profiles(seed: 0x4264) {
            let h264 = try #require(Self.codec("h264", in: profile))
            let videoProfile = Self.condition(.videoProfile, of: h264)
            #expect(videoProfile?.condition == .equalsAny)
            #expect(videoProfile?.value?.split(separator: "|").map(String.init)
                == ["high", "main", "baseline", "constrained baseline"] + (capabilities.avPlayer.decodesH264High10 ? ["high 10"] : []))
            #expect(Self.ranges(Self.condition(.videoRangeType, of: h264)) == ["SDR", "DOVIWithSDR"])
        }
    }

    /// AVPlayer tone-maps HDR on any Apple display, so the ranges with a base layer it decodes
    /// pass whatever the screen reports: gating them on the probe sent an SDR Apple TV a 4K
    /// tone-map it could not keep up with. Bare Dolby Vision has no base layer, so it needs
    /// hardware that decodes Dolby Vision itself.
    @Test("HEVC plays Main and Main 10 up to 10 bits in every range with a base layer, and bare Dolby Vision only where the hardware decodes it")
    func hevc() throws {
        let noBaseLayer: Set<VideoRangeType> = [.unknown, .dovi, .doviWithEL, .doviWithELHDR10Plus, .doviInvalid]
        let baseLayer = Set(VideoRangeType.allCases.filter { !noBaseLayer.contains($0) }.map(\.rawValue))
        for (capabilities, profile) in Self.profiles(seed: 0x4EFC) {
            let hevc = try #require(Self.codec("hevc", in: profile))
            let bitDepth = Self.condition(.videoBitDepth, of: hevc)
            #expect(bitDepth?.condition == .lessThanEqual && bitDepth?.value == "10")
            let videoProfile = Self.condition(.videoProfile, of: hevc)
            #expect(videoProfile?.condition == .equalsAny && videoProfile?.value == "main|main10")
            let range = Self.condition(.videoRangeType, of: hevc)
            #expect(range?.condition == .equalsAny)
            #expect(Self.ranges(range) == baseLayer.union(capabilities.hdr.contains(.dolbyVision) ? ["DOVI"] : []))
        }
    }

    /// The probe answers per codec family; the Main gate keeps High and Professional streams off a
    /// decoder that rejects them.
    @Test("AV1 is offered exactly when AVPlayer plays it, gated to Main, 10 bits, and SDR, HDR10 and HLG")
    func av1() {
        for (capabilities, profile) in Self.profiles(seed: 0xA701) {
            let av1 = Self.codec("av1", in: profile)
            #expect((av1 != nil) == capabilities.avPlayer.videoCodecs.contains(.av1))
            guard let av1 else { continue }
            #expect(Self.condition(.videoProfile, of: av1)?.value == "main")
            #expect(Self.condition(.videoBitDepth, of: av1)?.value == "10")
            #expect(Self.ranges(Self.condition(.videoRangeType, of: av1)) == ["SDR", "HDR10", "HDR10Plus", "HLG"])
            #expect(profile.codecProfiles?.count == 3)
        }
    }

    /// A condition the server cannot read on a stream is skipped rather than forcing a transcode.
    @Test("every video codec caps the picture at the device's resolution, and no condition is required")
    func resolutionCeiling() {
        for (capabilities, profile) in Self.profiles(seed: 0x4E50) {
            #expect((profile.codecProfiles ?? []).count >= 2)
            for codec in profile.codecProfiles ?? [] {
                #expect(codec.type == .video)
                let width = Self.condition(.width, of: codec)
                let height = Self.condition(.height, of: codec)
                #expect(width?.condition == .lessThanEqual && width?.value == String(capabilities.maxResolution.width), "\(codec.codec ?? "")")
                #expect(height?.condition == .lessThanEqual && height?.value == String(capabilities.maxResolution.height), "\(codec.codec ?? "")")
                #expect((codec.conditions ?? []).allSatisfy { $0.isRequired == false }, "\(codec.codec ?? "")")
            }
        }
    }

    /// With no ceiling the server applies its 8 Mbps default and re-encodes 4K HDR to 1080p SDR.
    @Test("both bitrate ceilings are the device's")
    func bitrate() {
        for (capabilities, profile) in Self.profiles(seed: 0xB17E) {
            #expect(profile.maxStreamingBitrate == Int(capabilities.maxBitrate.rawValue))
            #expect(profile.maxStaticBitrate == Int(capabilities.maxBitrate.rawValue))
        }
    }
}
