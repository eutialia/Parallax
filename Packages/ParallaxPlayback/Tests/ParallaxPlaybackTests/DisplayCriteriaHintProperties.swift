import Testing
import ParallaxCore
import ParallaxPlayback

@Suite("DisplayCriteriaHint")
struct DisplayCriteriaHintProperties {
    private static func videoStream(
        fps: Double? = 23.976,
        videoRange: String? = "SDR",
        videoRangeType: String? = nil
    ) -> MediaStreamInfo {
        MediaStreamInfo(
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
            videoRange: videoRange,
            videoRangeType: videoRangeType,
            frameRate: fps
        )
    }

    @Test("maps SDR, HDR10, and HLG streams with valid frame rates")
    func mapsSupportedRanges() throws {
        let sdr = try #require(PlayableAsset.DisplayCriteriaHint.from(mediaStreams: [
            Self.videoStream(fps: 24, videoRange: "SDR", videoRangeType: "SDR"),
        ]))
        #expect(sdr.refreshRate == 24)
        #expect(sdr.dynamicRange == .sdr)

        let hdr10 = try #require(PlayableAsset.DisplayCriteriaHint.from(mediaStreams: [
            Self.videoStream(fps: 23.976, videoRange: "HDR", videoRangeType: "HDR10"),
        ]))
        #expect(hdr10.refreshRate == Float(23.976))
        #expect(hdr10.dynamicRange == .hdr10)

        let hlg = try #require(PlayableAsset.DisplayCriteriaHint.from(mediaStreams: [
            Self.videoStream(fps: 50, videoRange: "HDR", videoRangeType: "HLG"),
        ]))
        #expect(hlg.refreshRate == 50)
        #expect(hlg.dynamicRange == .hlg)
    }

    @Test("returns nil for Dolby Vision in videoRangeType or videoRange so tvOS uses AVFoundation's probe",
          arguments: [
            ("HDR", "DOVI"),
            ("HDR", "DOVIWithHDR10"),
            ("HDR", "DOVIWithSDR"),
            ("HDR", "DolbyVision"),
            ("DOVI", nil),
            ("DolbyVision", nil),
          ] as [(String?, String?)])
    func defersDolbyVisionToSystemProbe(videoRange: String?, rangeType: String?) {
        let hint = PlayableAsset.DisplayCriteriaHint.from(mediaStreams: [
            Self.videoStream(fps: 23.976, videoRange: videoRange, videoRangeType: rangeType),
        ])
        #expect(hint == nil)
    }

    @Test("returns nil when dynamic range is missing, unknown, or ambiguous bare HDR",
          arguments: [
            (nil, nil),
            ("", ""),
            ("UNKNOWN", nil),
            ("HDR", nil),
            ("HDR", ""),
          ] as [(String?, String?)])
    func defersUnknownOrAmbiguousRange(videoRange: String?, rangeType: String?) {
        let hint = PlayableAsset.DisplayCriteriaHint.from(mediaStreams: [
            Self.videoStream(fps: 23.976, videoRange: videoRange, videoRangeType: rangeType),
        ])
        #expect(hint == nil)
    }

    @Test("rejects missing, non-positive, non-finite, or out-of-range frame rates",
          arguments: [nil, 0.0, -24.0, 0.5, 300.0, Double.nan, Double.infinity] as [Double?])
    func rejectsInvalidFrameRates(fps: Double?) {
        let hint = PlayableAsset.DisplayCriteriaHint.from(mediaStreams: [
            Self.videoStream(fps: fps, videoRange: "SDR"),
        ])
        #expect(hint == nil)
    }

    @Test("returns nil when no video stream is present")
    func requiresVideoStream() {
        #expect(PlayableAsset.DisplayCriteriaHint.from(mediaStreams: []) == nil)
    }
}
