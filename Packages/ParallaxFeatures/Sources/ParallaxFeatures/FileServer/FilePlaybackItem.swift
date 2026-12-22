import CoreGraphics
import Foundation
import CoreMedia
import ParallaxCore
import ParallaxPlayback
import ParallaxSubtitles

/// A text subtitle stored in the played file, which the app draws from the lines the bridge
/// reads out of it.
public nonisolated struct FileSubtitle: Sendable {
    public enum Format: Sendable { case ass, srt }

    /// The stream's place in the file.
    public let stream: Int
    public let format: Format
    public let title: String?
    public let language: String?
    public let isForced: Bool
    public let isHearingImpaired: Bool
    public let lines: SubtitleLineStream

    public init(
        stream: Int, format: Format, title: String?, language: String?, isForced: Bool, isHearingImpaired: Bool,
        lines: SubtitleLineStream
    ) {
        self.stream = stream
        self.format = format
        self.title = title
        self.language = language
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
        self.lines = lines
    }
}

/// Everything `PlayerViewModel.start(fileItem:)` needs to play a file-server file, resolved by the
/// caller so the view model never imports the file-server layer.
public nonisolated struct FilePlaybackItem: Sendable {
    /// The key `FileResumeStore` saves and reads local resume positions under.
    public let resumeKey: FileResumeKey
    /// The local media server's URL for the file. Carries no credentials.
    public let url: URL
    public let title: String
    /// Resume offset from `FileResumeStore`, or nil for a fresh start. No file server holds progress.
    public let startTime: CMTime?
    /// Sibling subtitle files, keyed by a synthetic stream index, mirroring the Jellyfin
    /// path's `subtitleStreamURLs`.
    public let subtitleURLs: [Int: URL]
    /// A menu label per sidecar, keyed the same as `subtitleURLs`. A missing key falls back
    /// to a generated name.
    public let subtitleLabels: [Int: String]
    /// The text subtitles stored in the file itself, in file order.
    public let fileSubtitles: [FileSubtitle]
    /// The chapters the delivery read out of the file. Empty for a file with none, and for an
    /// MP4 or MOV whose chapters are a chapter track, which the engine reads.
    public let chapters: [Chapter]
    /// What became of each of the file's streams on its way to AVPlayer. Nil when not known.
    public let delivery: DeliveryFacts?
    /// What a bridged delivery has cost so far. Nil for a file AVPlayer reads as stored.
    public let bridgeActivity: @Sendable () async -> BridgeActivity?
    /// The stretches of the video the file holds no pictures for, all of them each time the
    /// delivery finds one more. Never yields for a file AVPlayer reads as stored.
    public let emptyStretches: @Sendable () -> AsyncStream<[EmptyStretch]>
    /// Upright display aspect ratio (`width / height`) of the video, known before any scrub runs.
    public let previewAspectRatio: Double?
    /// Native refresh rate and non-Dolby-Vision dynamic range for tvOS Match Content.
    public let displayHint: PlayableAsset.DisplayCriteriaHint?
    /// Live transport quality observed for this file server (used for dynamic startup buffering).
    public let linkQuality: LinkQuality?
    /// Peak stream bitrate in bits per second when known at open (e.g. bridged files).
    public let estimatedBitrateBitsPerSecond: Double?
    /// Cache bucket key for the scrub preview at a given player time.
    public let previewBucket: (@Sendable (Duration) -> Int64)?
    /// Decodes a single scrub preview frame near a given player time.
    public let previewFrame: (@Sendable (Duration) async -> CGImage?)?
    /// Keeps the picture at a position, in seconds, as the film's tile while it is stopped there.
    /// Runs before `cleanup`, while the delivery can still read the file.
    public let keepResumeFrame: @Sendable (Double) async -> Void
    /// Stops the local media server and releases its reader when the session ends.
    public let cleanup: @Sendable () async -> Void

    public init(
        resumeKey: FileResumeKey,
        url: URL,
        title: String,
        startTime: CMTime? = nil,
        subtitleURLs: [Int: URL] = [:],
        subtitleLabels: [Int: String] = [:],
        fileSubtitles: [FileSubtitle] = [],
        chapters: [Chapter] = [],
        delivery: DeliveryFacts? = nil,
        bridgeActivity: @escaping @Sendable () async -> BridgeActivity? = { nil },
        emptyStretches: @escaping @Sendable () -> AsyncStream<[EmptyStretch]> = { AsyncStream { $0.finish() } },
        previewAspectRatio: Double? = nil,
        displayHint: PlayableAsset.DisplayCriteriaHint? = nil,
        linkQuality: LinkQuality? = nil,
        estimatedBitrateBitsPerSecond: Double? = nil,
        previewBucket: (@Sendable (Duration) -> Int64)? = nil,
        previewFrame: (@Sendable (Duration) async -> CGImage?)? = nil,
        keepResumeFrame: @escaping @Sendable (Double) async -> Void = { _ in },
        cleanup: @escaping @Sendable () async -> Void = {}
    ) {
        self.resumeKey = resumeKey
        self.url = url
        self.title = title
        self.startTime = startTime
        self.subtitleURLs = subtitleURLs
        self.subtitleLabels = subtitleLabels
        self.fileSubtitles = fileSubtitles
        self.chapters = chapters
        self.delivery = delivery
        self.bridgeActivity = bridgeActivity
        self.emptyStretches = emptyStretches
        self.previewAspectRatio = previewAspectRatio
        self.displayHint = displayHint
        self.linkQuality = linkQuality
        self.estimatedBitrateBitsPerSecond = estimatedBitrateBitsPerSecond
        self.previewBucket = previewBucket
        self.previewFrame = previewFrame
        self.keepResumeFrame = keepResumeFrame
        self.cleanup = cleanup
    }
}
