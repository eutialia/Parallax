import Foundation
import ParallaxCore

/// Names a track the engine lists, from what the playback source calls it and what the server
/// knows of it.
///
/// AVFoundation names an option by its language, with "SDH" after it for a subtitle for the
/// hard of hearing, and never by the title the file gives the track. The server's
/// `MediaStreamInfo` has that title. The option's language is the fuller one ("zh-Hant-TW"
/// against the server's "chi"), so the name starts from it.
public enum JellyfinTrackMatcher {
    /// The server subtitle stream an ENGINE-inventoried subtitle track corresponds
    /// to, when the join is unambiguous. Public because the app needs it on the
    /// Jellyfin direct-play path: text streams are drawn client-side from their
    /// sidecar URLs, but an IMAGE stream has no sidecar, so the menu row has to keep
    /// the engine's own track id (`.avKitOption`) for the engine to render it.
    ///
    /// Subtitle-only facade over `matchedStream(kind:…)` so `AVKitTrackNaming.Kind`
    /// stays internal to this package.
    public static func matchedSubtitleStream(
        languageCode: String?,
        trackCount: Int,
        streams: [MediaStreamInfo],
        defaultStreamIndex: Int?
    ) -> MediaStreamInfo? {
        matchedStream(
            kind: .subtitle,
            optionLanguage: languageCode,
            optionCount: trackCount,
            streams: streams,
            defaultStreamIndex: defaultStreamIndex
        )
    }

    static func name(
        kind: AVKitTrackNaming.Kind,
        optionDisplayName: String,
        optionLanguage: String?,
        ordinal: Int,
        matched: MediaStreamInfo?
    ) -> String {
        guard let own = AVKitTrackNaming.nonGenericDisplayName(optionDisplayName) else {
            return matched?.preferredMenuName() ?? TrackDisplay.languageName(optionLanguage) ?? "\(kind.label) \(ordinal)"
        }
        let title = matched?.title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? own
        let language = TrackDisplay.languageName(optionLanguage) == nil ? matched?.language : optionLanguage
        let named = switch kind {
        case .audio: TrackDisplay.audioName(title: title, language: language)
        case .subtitle: TrackDisplay.subtitleName(title: title, language: language)
        }
        return named ?? own
    }

    /// The server stream of each audio option, in the options' order.
    ///
    /// AVFoundation lists a file's audio tracks in the file's order, which is the order the
    /// server numbers its streams in. So when it lists as many as the file stores, by the
    /// server's count, and no pair names two different languages, each option is the stream at
    /// its place: the one join that tells two tracks of one language apart. Otherwise each
    /// option joins on its own, as `matchedStream` says.
    static func matchedAudioStreams(
        optionLanguages: [String?], streams: [MediaStreamInfo], defaultStreamIndex: Int?
    ) -> [MediaStreamInfo?] {
        let stored = streams.filter { $0.kind == .audio && !$0.isExternal }.sorted { $0.index < $1.index }
        let agree = zip(optionLanguages, stored).allSatisfy { option, stream in
            TrackDisplay.languageName(option) == nil || TrackDisplay.languageName(stream.language) == nil
                || TrackLanguage.matches(option, stream.language)
        }
        if stored.count == optionLanguages.count, agree { return stored }
        return optionLanguages.map {
            matchedStream(
                kind: .audio, optionLanguage: $0, optionCount: optionLanguages.count,
                streams: streams, defaultStreamIndex: defaultStreamIndex)
        }
    }

    /// The server stream this manifest option corresponds to, when the join is
    /// unambiguous — also the source of the menus' codec/format detail line on
    /// the AVKit path (the manifest itself never carries codec metadata).
    static func matchedStream(
        kind: AVKitTrackNaming.Kind,
        optionLanguage: String?,
        optionCount: Int,
        streams: [MediaStreamInfo],
        defaultStreamIndex: Int?
    ) -> MediaStreamInfo? {
        let candidates = streams.filter { sameKind(kind, $0.kind) }

        // A single rendition in the manifest is the one the server transcoded —
        // identify it by the server's chosen default index, or fall through to
        // the lone candidate.
        if optionCount == 1 {
            if let idx = defaultStreamIndex,
               let stream = candidates.first(where: { $0.index == idx }) {
                return stream
            }
            if candidates.count == 1 {
                return candidates.first
            }
        }

        // Multiple renditions: match on language (the only reliable join when the
        // manifest dropped names) — but only when it is UNAMBIGUOUS. If several
        // server streams share the language (e.g. two "zho" streams that differ
        // only by script, Traditional vs Simplified), language can't disambiguate
        // them, so fall through to AVFoundation's own script-aware locale name
        // rather than slapping the first stream's title on every variant.
        // TrackLanguage normalizes both sides to alpha-3: Jellyfin reports ISO
        // 639-2 — often the BIBLIOGRAPHIC form ("fre"/"ger"/"chi"), which ICU
        // doesn't recognize — while AVFoundation's extendedLanguageTag yields
        // BCP-47 ("en", "zh-Hant"). Without the shared map, every B-form pair
        // missed and the track fell back to a bare "Audio N" ordinal.
        if let language = optionLanguage {
            let matches = candidates.filter { TrackLanguage.matches($0.language, language) }
            if matches.count == 1 {
                return matches[0]
            }
        }
        return nil
    }

    private static func sameKind(_ kind: AVKitTrackNaming.Kind, _ streamKind: MediaStreamInfo.Kind) -> Bool {
        switch kind {
        case .audio: return streamKind == .audio
        case .subtitle: return streamKind == .subtitle
        }
    }
}
