import Foundation
import ParallaxCore

public struct AudioTrack: Sendable, Hashable {
    public let id: TrackID
    public let displayName: String
    public let languageCode: String?
    /// Secondary menu line — what the track is made of, e.g. "TrueHD · 7.1"
    /// (codec · channel layout). Nil when the source path (engine inventory on
    /// direct-play without server metadata) doesn't expose codec detail.
    public let detailLabel: String?
    /// Whether this track is delivered re-encoded on the current device (transcode
    /// path, source codec not in the copy set). False = delivered as-is ("Direct Play").
    public let isTranscode: Bool
    /// The delivered codec when transcoding, e.g. "AAC". Nil when not transcoding.
    public let transcodeTarget: String?
    /// How many channels the track is delivered in when transcoding. Nil when not transcoding,
    /// and while the count is not known: a server decides it and says so only by playing.
    public let transcodeChannels: Int?
    /// True when this device cannot decode the track's codec, so picking it would play
    /// silence. The UI shows such a track as unavailable and never offers it for selection,
    /// and automatic language matching skips it.
    public let isUnsupported: Bool

    public init(
        id: TrackID,
        displayName: String,
        languageCode: String?,
        detailLabel: String? = nil,
        isTranscode: Bool = false,
        transcodeTarget: String? = nil,
        transcodeChannels: Int? = nil,
        isUnsupported: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.languageCode = languageCode
        self.detailLabel = detailLabel
        self.isTranscode = isTranscode
        self.transcodeTarget = transcodeTarget
        self.transcodeChannels = transcodeChannels
        self.isUnsupported = isUnsupported
    }

    /// The channel layout the track plays in ("7.1"), so the player's audio chip can read
    /// "English 7.1". A track delivered as stored plays the layout `detailLabel`'s
    /// "codec · channels" names; a transcoded one plays the layout it is delivered in, which
    /// can be narrower. Nil when that is not known, so the chip falls back to the name alone.
    public var channelLabel: String? {
        if isTranscode { return TrackDisplay.channelLayout(transcodeChannels) }
        guard let detailLabel else { return nil }
        let parts = detailLabel.split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, let channels = parts.last, !channels.isEmpty else { return nil }
        return channels
    }
}
