import Foundation
import ParallaxCore

/// Pure naming/identity helpers for AVFoundation media-selection options.
///
/// HLS transcode manifests (e.g. Jellyfin's `master.m3u8`) frequently omit a
/// per-rendition `NAME`/`LANGUAGE`, so AVFoundation's `AVMediaSelectionOption.displayName`
/// collapses to a localized "Unknown". These helpers fall back to a localized
/// language name and finally a stable ordinal label, so the track menus never
/// show a bare "Unknown".
enum AVKitTrackNaming {
    enum Kind {
        case audio
        case subtitle

        var label: String {
            switch self {
            case .audio: return "Audio"
            case .subtitle: return "Subtitle"
            }
        }
    }

    /// Resolve a user-facing track name.
    ///
    /// Priority: a meaningful `displayName` → localized language name → "Audio N"/"Subtitle N".
    /// `ordinal` is the 1-based position among displayed tracks of this kind.
    static func resolvedName(
        displayName: String,
        languageCode: String?,
        kind: Kind,
        ordinal: Int
    ) -> String {
        nonGenericDisplayName(displayName) ?? TrackDisplay.languageName(languageCode)
            ?? "\(kind.label) \(ordinal)"
    }

    /// Just the first tier: the option's own name when it isn't a placeholder,
    /// else `nil`. Kept distinct from the language tier so a caller can slot a
    /// richer source (e.g. server metadata) ahead of a bare language name.
    static func nonGenericDisplayName(_ displayName: String) -> String? {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenericPlaceholder(trimmed) else { return nil }
        return trimmed
    }

    /// What an asset's audio track is stored as.
    struct AudioFormat: Equatable {
        /// The four-character code of the track's format description: 'ac-3'.
        let subType: UInt32
        /// Zero when the description does not say.
        let channels: Int
    }

    /// The detail line of each audio option, from the asset's audio tracks: "Dolby Digital · 5.1".
    /// An option does not say which track it is, so option and track pair up by place, and only
    /// when there are as many of one as of the other and every option names its track's format.
    /// Nil when they do not pair up: a detail on the wrong track is worse than none.
    static func audioDetails(of tracks: [AudioFormat], pairedWith optionSubTypes: [[UInt32]]) -> [String?]? {
        guard !tracks.isEmpty, tracks.count == optionSubTypes.count,
              zip(tracks, optionSubTypes).allSatisfy({ $1.contains($0.subType) })
        else { return nil }
        return tracks.map {
            TrackDisplay.audioDetail(codec: codecName(ofSubType: $0.subType), channels: $0.channels > 0 ? $0.channels : nil)
        }
    }

    /// The codec name `TrackDisplay` knows for a Core Audio format code. The code itself for
    /// one it has no name for.
    private static func codecName(ofSubType subType: UInt32) -> String {
        let code = String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: subType >> $0) }, as: UTF8.self)
        return switch code {
        case "aac ", "aach", "aacp", "aacl", "aace": "aac"
        case "ac-3": "ac3"
        case "ec-3": "eac3"
        case ".mp3": "mp3"
        case ".mp2": "mp2"
        case "lpcm": "pcm"
        default: code.trimmingCharacters(in: .whitespaces)
        }
    }

    /// AVFoundation names an option with no name of its own by its language, and one of
    /// undetermined language by the locale's name for `und` ("Unknown language"); a manifest's
    /// own placeholder reads "Unknown". None of these names the track.
    private static func isGenericPlaceholder(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered == "unknown" || lowered == "und" || lowered == "undetermined"
            || lowered == Locale.current.localizedString(forLanguageCode: "und")?.lowercased()
    }
}
