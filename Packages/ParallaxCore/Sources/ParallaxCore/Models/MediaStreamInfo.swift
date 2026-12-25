import CoreGraphics
import Foundation

/// Authoritative per-stream track metadata from the media server, carried
/// through to the player so track menus can show real names ("English ·
/// TrueHD 7.1") instead of whatever a transcode manifest happens to expose.
///
/// Neutral by design: lives in Core so ParallaxJellyfin can populate it and
/// ParallaxPlayback can consume it without either depending on the other.
public struct MediaStreamInfo: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case video
        case audio
        case subtitle
        case other
    }

    /// The stream's index within its source media (Jellyfin's `MediaStream.index`).
    /// Stable identity and the key the server uses for `AudioStreamIndex` /
    /// `SubtitleStreamIndex` selection.
    public let index: Int
    public let kind: Kind
    /// The server's pre-formatted label, e.g. "English - TrueHD 7.1 - Default".
    /// Display fallback only — it bakes codec/layout into the name, which the
    /// menus now show on their own detail line (see `menuLabel`).
    public let displayTitle: String?
    /// The stream's own name from the container ("Director's Commentary"),
    /// without the server's codec/default decoration. Nil when the muxer set none.
    public let title: String?
    public let language: String?
    public let codec: String?
    public let channels: Int?
    /// A sidecar stream (external file), not muxed into the source container.
    public let isExternal: Bool
    public let isForced: Bool
    public let isDefault: Bool
    /// SDH (Subtitles for the Deaf and Hard-of-Hearing) subtitle track.
    public let isHearingImpaired: Bool

    // MARK: Debug / diagnostic fields (nil unless the server reported them)

    /// Codec profile, e.g. "Main 10", "High".
    public let profile: String?
    public let bitDepth: Int?
    public let width: Int?
    public let height: Int?
    /// The shown width over the shown height of a picture whose pixels are not square. Nil for
    /// square ones, whose shape `width` and `height` give.
    public let anamorphicAspectRatio: Double?
    /// "SDR" / "HDR" (Jellyfin `VideoRange`).
    public let videoRange: String?
    /// Granular HDR flavour: "HDR10" / "HLG" / "DOVI" / … (Jellyfin `VideoRangeType`).
    public let videoRangeType: String?
    public let colorSpace: String?
    /// Stream bitrate in bits per second.
    public let bitRate: Int?
    public let frameRate: Double?
    /// Audio sample rate in Hz.
    public let sampleRate: Int?
    /// How the server delivers a subtitle: "Embed" / "External" / "Hls" / "Encode" /
    /// "Drop". The key diagnostic for sync + render problems — "Hls" is segmented
    /// WebVTT (the AVFoundation desync path) and "Encode" is burned-in.
    public let subtitleDeliveryMethod: String?

    public var id: Int { index }

    public init(
        index: Int,
        kind: Kind,
        displayTitle: String?,
        title: String? = nil,
        language: String?,
        codec: String?,
        channels: Int?,
        isExternal: Bool,
        isForced: Bool,
        isDefault: Bool,
        isHearingImpaired: Bool = false,
        profile: String? = nil,
        bitDepth: Int? = nil,
        width: Int? = nil,
        height: Int? = nil,
        anamorphicAspectRatio: Double? = nil,
        videoRange: String? = nil,
        videoRangeType: String? = nil,
        colorSpace: String? = nil,
        bitRate: Int? = nil,
        frameRate: Double? = nil,
        sampleRate: Int? = nil,
        subtitleDeliveryMethod: String? = nil
    ) {
        self.index = index
        self.kind = kind
        self.displayTitle = displayTitle
        self.title = title
        self.language = language
        self.codec = codec
        self.channels = channels
        self.isExternal = isExternal
        self.isForced = isForced
        self.isDefault = isDefault
        self.isHearingImpaired = isHearingImpaired
        self.profile = profile
        self.bitDepth = bitDepth
        self.width = width
        self.height = height
        self.anamorphicAspectRatio = anamorphicAspectRatio
        self.videoRange = videoRange
        self.videoRangeType = videoRangeType
        self.colorSpace = colorSpace
        self.bitRate = bitRate
        self.frameRate = frameRate
        self.sampleRate = sampleRate
        self.subtitleDeliveryMethod = subtitleDeliveryMethod
    }
}

public extension MediaStreamInfo {
    /// A video stream's picture. Nil when the server gave no size.
    var picture: PictureShape? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return PictureShape(
            stored: CGSize(width: width, height: height),
            aspectRatio: anamorphicAspectRatio ?? Double(width) / Double(height))
    }

    /// A menu-ready PRIMARY name — just who the track is, never what it's made
    /// of (codec/layout live on the menus' detail line). An audio track is named
    /// as `TrackDisplay.audioName` says: its language, then its title when that
    /// adds something, and a subtitle as `TrackDisplay.subtitleName` says, by the
    /// same rule. Either falls to the server's
    /// display title as a last resort (it bakes in codec noise) → "Track N".
    /// Single source of truth, shared by the transcode menu and the AVKit track
    /// matcher.
    var menuLabel: String { preferredMenuName() ?? "Track \(index)" }

    /// The nil-falling core of `menuLabel`, for callers with their own final
    /// fallback (the AVKit matcher prefers its ordinal "Audio N" over "Track N").
    func preferredMenuName() -> String? {
        let named = switch kind {
        case .audio: TrackDisplay.audioName(title: title, language: language)
        case .subtitle: TrackDisplay.subtitleName(title: title, language: language)
        case .video, .other: Self.nonEmpty(title).map(Self.strippingDefaultSuffix) ?? TrackDisplay.languageName(language)
        }
        if let named { return named }
        if let displayTitle = Self.nonEmpty(displayTitle) {
            return Self.strippingDefaultSuffix(displayTitle)
        }
        return nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Trims `title` and drops a trailing " - Default".
    static func strippingDefaultSuffix(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = " - Default"
        return trimmed.hasSuffix(suffix) ? String(trimmed.dropLast(suffix.count)) : trimmed
    }

    /// Every codec identifier a media server reports for an IMAGE-based subtitle
    /// (a picture per cue, not text). The same format shows up under more than one
    /// spelling because servers echo whatever the container/ffmpeg called it —
    /// "pgssub" and "hdmv_pgs_subtitle" are the same PGS track.
    ///
    /// ONE vocabulary, two readers with DIFFERENT matching strategies, on purpose:
    /// the Jellyfin device profile declares a burn-in SubtitleProfile per entry here
    /// (the server matches profiles by plain string equality, so these must be the
    /// literal spellings servers report), while `isImageSubtitle` below stays
    /// substring-tolerant over the markers — a spelling outside this list (a bare
    /// "pgs", a future "pgs_subtitle") must still classify as an image sub, because
    /// misreading one as TEXT builds a sidecar URL for a picture track that then
    /// renders nothing. Lower-case: every comparison lower-cases its input first.
    static let imageSubtitleCodecs: [String] = [
        "pgssub", "hdmv_pgs_subtitle",
        "dvdsub", "dvd_subtitle", "vobsub",
        "dvbsub", "dvb_subtitle",
        "xsub",
    ]

    /// Substring markers covering every spelling family in `imageSubtitleCodecs`,
    /// plus whatever variants servers invent around them.
    private static let imageSubtitleMarkers = ["pgs", "vobsub", "dvdsub", "dvd_subtitle", "dvbsub", "dvb_subtitle", "xsub"]

    /// An image-based subtitle (PGS / VobSub / DVD / DVB) — the server can only
    /// deliver these by burning them into the video (never a client-side sidecar).
    /// Text formats (SubRip, ASS, WebVTT…) ride along in the HLS manifest and need
    /// no burn-in. On the transcode path an image sub is still offered — as an
    /// explicit opt-in "Burn-in" pick (see `PlayerViewModel.populateTranscodeMenus`
    /// and `selectSubtitleTrack`) — since picking one costs a full re-encode.
    var isImageSubtitle: Bool {
        guard kind == .subtitle, let codec = codec?.lowercased() else { return false }
        return Self.imageSubtitleMarkers.contains { codec.contains($0) }
    }
}
