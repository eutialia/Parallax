import Foundation
import CoreMedia
import ParallaxCore

public struct PlayableAsset: Sendable {
    /// Video timing & dynamic-range hint known ahead of AVFoundation probing, used on tvOS to
    /// build `AVDisplayCriteria(refreshRate:formatDescription:)` without an extra URL probe.
    /// Dolby Vision deliberately returns `nil` so tvOS falls back to `AVAsset.load(.preferredDisplayCriteria)`
    /// and preserves native Dolby Vision signaling.
    public struct DisplayCriteriaHint: Sendable, Equatable {
        public enum DynamicRange: Sendable, Equatable {
            case sdr
            case hdr10
            case hlg
        }

        public let refreshRate: Float
        public let dynamicRange: DynamicRange

        public init?(refreshRate: Double, dynamicRange: DynamicRange) {
            guard refreshRate.isFinite, refreshRate > 1, refreshRate <= 240 else { return nil }
            self.refreshRate = Float(refreshRate)
            self.dynamicRange = dynamicRange
        }

        /// Derives a display-criteria hint from server-reported stream metadata, returning `nil`
        /// when frame rate is absent, when dynamic range is unknown/ambiguous, or when the stream
        /// carries Dolby Vision (which requires the asset's full `dvcC`/`dvh1` format description).
        public static func from(mediaStreams: [MediaStreamInfo]) -> DisplayCriteriaHint? {
            guard let video = mediaStreams.first(where: { $0.kind == .video }),
                  let fps = video.frameRate
            else { return nil }

            let rangeType = video.videoRangeType?.uppercased() ?? ""
            let range = video.videoRange?.uppercased() ?? ""
            if rangeType.contains("DOVI") || rangeType.contains("DOLBY")
                || range.contains("DOVI") || range.contains("DOLBY") {
                return nil
            }
            let dynamicRange: DynamicRange
            if rangeType.contains("HLG") {
                dynamicRange = .hlg
            } else if rangeType.contains("HDR10") || rangeType.contains("PQ") {
                dynamicRange = .hdr10
            } else if rangeType == "SDR" || (rangeType.isEmpty && range == "SDR") {
                dynamicRange = .sdr
            } else {
                return nil
            }
            return DisplayCriteriaHint(refreshRate: fps, dynamicRange: dynamicRange)
        }
    }

    public let url: URL
    public let startTime: CMTime?
    /// Authoritative server-side track metadata used to label the engine's
    /// tracks (a transcode manifest often omits names/languages).
    public let mediaStreams: [MediaStreamInfo]
    /// Source stream index of the single transcoded audio/subtitle rendition,
    /// so the engine can name the one track the manifest carries.
    public let defaultAudioStreamIndex: Int?
    public let defaultSubtitleStreamIndex: Int?
    /// The app draws every text subtitle itself, so the engine must never draw one. Left alone,
    /// AVFoundation selects a default or forced legible option and renders it under the overlay.
    public let engineSubtitlesDisabled: Bool
    /// Explicit HTTP `User-Agent` for `AVURLAsset` requests (`AVURLAssetHTTPUserAgentKey`).
    /// Jellyfin hashes the HTTP `User-Agent` into its HLS transcode session output path, so the
    /// pre-warmer and `AVPlayer` must send the same `User-Agent` or Jellyfin kills the warmed
    /// ffmpeg job and spawns a new one when `AVPlayer` connects.
    public let httpUserAgent: String?
    /// The engine reads the chapter track of an MP4 or MOV and reports its chapters when the
    /// item is ready. Reading it costs requests of its own, so it is asked for only of a
    /// file AVPlayer opens itself, where nothing else has listed the file's chapters.
    public let listsChapterTrack: Bool
    /// Optional per-asset startup forward-buffer duration override in seconds (e.g. `1.0` for
    /// local SMB loopback or local-LAN direct play so 4K remuxes don't pre-buffer 3 s upfront).
    /// `nil` falls back to the engine's `StartupTuning`. Released to `0` on first `.playing` beat.
    public let preferredStartupBufferSeconds: Double?
    /// Known video display criteria for tvOS early Match Content signaling, or `nil` to probe the
    /// asset directly.
    public let displayHint: DisplayCriteriaHint?

    public init(
        url: URL,
        startTime: CMTime?,
        mediaStreams: [MediaStreamInfo] = [],
        defaultAudioStreamIndex: Int? = nil,
        defaultSubtitleStreamIndex: Int? = nil,
        engineSubtitlesDisabled: Bool = false,
        httpUserAgent: String? = nil,
        listsChapterTrack: Bool = false,
        preferredStartupBufferSeconds: Double? = nil,
        displayHint: DisplayCriteriaHint? = nil
    ) {
        self.url = url
        self.startTime = startTime
        self.mediaStreams = mediaStreams
        self.defaultAudioStreamIndex = defaultAudioStreamIndex
        self.defaultSubtitleStreamIndex = defaultSubtitleStreamIndex
        self.engineSubtitlesDisabled = engineSubtitlesDisabled
        self.httpUserAgent = httpUserAgent
        self.listsChapterTrack = listsChapterTrack
        self.preferredStartupBufferSeconds = preferredStartupBufferSeconds
        self.displayHint = displayHint
    }
}
