import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback

/// The player's track menus as functions of what the server resolved and what the engine
/// reports: which rows exist, what they are called, and who draws each subtitle.
enum PlayerTrackMenus {
    /// The direct-play subtitle menu.
    ///
    /// **Jellyfin: the row's renderer decides its id, per stream.**
    /// `PlaybackInfoService` builds a sidecar URL for every TEXT stream — embedded
    /// ones included — so those become `.jellyfinStream` rows, fetched and drawn by
    /// our own libass, taking the user's settings. An IMAGE stream has no sidecar, so
    /// it keeps the ENGINE's inventory row (`.avKitOption`, joined to the server's metadata by
    /// `JellyfinTrackMatcher`) and the engine draws the bitmaps locally, for free.
    /// Only an image stream the engine can't be matched to falls back to a server
    /// burn-in pick — a full re-encode, so it is the last resort, not the default.
    ///
    /// **SMB keeps the engine's inventory** and appends `fileExternals`: the text
    /// subtitles stored in the file (`fileSubtitleTracks`) and the subtitle files
    /// matched to it by name, all drawn by our own libass.
    static func directPlaySubtitleMenu(
        engineTracks: [SubtitleTrack],
        resolved: ResolvedPlayback?,
        fileExternals: [SubtitleTrack]
    ) -> DirectPlaySubtitleMenu {
        let streams = resolved?.mediaStreams.filter { $0.kind == .subtitle } ?? []
        guard let resolved, !streams.isEmpty else {
            return DirectPlaySubtitleMenu(
                tracks: engineTracks + (resolved.map(externalSubtitleTracks) ?? fileExternals),
                rowIDsByStream: [:]
            )
        }
        let engineByStream = engineTracksByStreamIndex(
            engineTracks: engineTracks,
            streams: streams,
            defaultStreamIndex: resolved.defaultSubtitleStreamIndex
        )
        let tracks = streams.map { stream in
            if resolved.subtitleStreamURLs[stream.index] != nil {
                return subtitleTrack(from: stream)          // text → we draw it
            }
            if let engineTrack = engineByStream[stream.index] {
                return engineRenderedSubtitle(stream: stream, engineTrack: engineTrack)
            }
            return subtitleTrack(from: stream)              // no renderer → server burn-in
        }
        return DirectPlaySubtitleMenu(
            tracks: tracks,
            // First writer wins, for the same reason `engineTracksByStreamIndex` says so:
            // a server that repeats a stream index is malformed, and the later row is no
            // better a guess than the first.
            rowIDsByStream: Dictionary(zip(streams.map(\.index), tracks.map(\.id))) { first, _ in first }
        )
    }

    /// The direct-play menu plus the join a *server preference* needs.
    ///
    /// A row's id names its RENDERER (`.jellyfinStream` for one we draw,
    /// `.avKitOption` for one the engine draws), so nothing in the row itself says
    /// which server stream it came from. `rowIDsByStream` is that answer, recorded
    /// where the rows are built rather than re-derived later — a second derivation
    /// could disagree with the menu, and then a default would tick a row that isn't
    /// there. Empty on SMB/local, which has no server stream list at all.
    struct DirectPlaySubtitleMenu {
        let tracks: [SubtitleTrack]
        let rowIDsByStream: [Int: TrackID]
    }

    /// Whether the ENGINE is what draws this session's subtitles — the read side of
    /// `PlayableAsset.engineSubtitlesDisabled`. Always true off-Jellyfin (SMB/local:
    /// the engine's inventory is all there is).
    static func engineRendersSubtitles(_ resolved: ResolvedPlayback?) -> Bool {
        guard let resolved else { return true }
        return !resolved.clientRendersAllSubtitles
    }

    /// Joins the engine's own subtitle inventory to the server's stream list, so an
    /// image stream can be offered under the engine track that actually renders it.
    ///
    /// Deliberately matched against ALL subtitle streams, not just the image ones:
    /// narrowing the candidates would let a text engine track match the lone image
    /// stream by elimination and hand the menu the wrong id. `JellyfinTrackMatcher`
    /// returns nil for an ambiguous join (two same-language streams), which costs the
    /// image sub its engine row and falls it back to burn-in — degraded, never wrong.
    static func engineTracksByStreamIndex(
        engineTracks: [SubtitleTrack],
        streams: [MediaStreamInfo],
        defaultStreamIndex: Int?
    ) -> [Int: SubtitleTrack] {
        var byStream: [Int: SubtitleTrack] = [:]
        for track in engineTracks {
            guard let stream = JellyfinTrackMatcher.matchedSubtitleStream(
                languageCode: track.languageCode,
                trackCount: engineTracks.count,
                streams: streams,
                defaultStreamIndex: defaultStreamIndex
            ) else { continue }
            // First writer wins: two engine tracks resolving to one stream is an
            // ambiguous join, and the later one is no better a guess than the first.
            if byStream[stream.index] == nil { byStream[stream.index] = track }
        }
        return byStream
    }

    /// A menu row for a stream the ENGINE renders: the engine's id (that's what
    /// `setSubtitleTrack` needs) under the server's naming (that's what a person
    /// picks by). Not `isBurnedIn` — nothing is re-encoded; the bitmaps are composited
    /// locally.
    static func engineRenderedSubtitle(
        stream: MediaStreamInfo,
        engineTrack: SubtitleTrack
    ) -> SubtitleTrack {
        SubtitleTrack(
            id: engineTrack.id,
            displayName: stream.menuLabel,
            languageCode: stream.language ?? engineTrack.languageCode,
            isForced: stream.isForced || TrackDisplay.subtitleMarks(inTitle: stream.title).isForced,
            detailLabel: TrackDisplay.subtitleFormatName(stream.codec),
            isExternal: stream.isExternal,
            isSDH: stream.isHearingImpaired || TrackDisplay.subtitleMarks(inTitle: stream.title).isSDH,
            isBurnedIn: false
        )
    }

    /// External (sidecar) text subtitles from the server, as direct-play menu entries
    /// with `.jellyfinStream` ids. All sidecar text renders client-side
    /// (`SubtitleOverlayView`, fed by `loadSidecarSubtitle`, requesting ass/ssa/srt
    /// verbatim so authored styling survives) rather than through the engine, whose
    /// inventory already carries the embedded subs. Image subs are excluded here by
    /// policy: they go through server burn-in. Labels come from the server, so they
    /// read "English" etc. instead of a generic "Track N".
    static func externalSubtitleTracks(from resolved: ResolvedPlayback) -> [SubtitleTrack] {
        resolved.mediaStreams
            .filter { $0.kind == .subtitle && $0.isExternal && !$0.isImageSubtitle }
            .map(subtitleTrack(from:))
    }

    /// SMB analog of `externalSubtitleTracks(from resolved:)` — there's no `resolved`
    /// stream list on the SMB path, only the filename-matched `[index: URL]` map + the
    /// resolver's `[index: label]`. Builds the same `.jellyfinStream`-id, client-rendered
    /// external tracks (so `selectSubtitleTrack` → `activateSidecarSubtitle` → the overlay
    /// path works identically) with the resolver's labels and the file extension as detail.
    /// Ordered by index for a stable menu. `SidecarSubtitleFinder` matches only the formats
    /// the renderer can draw, so every URL here is a row.
    static func externalSubtitleTracks(urls: [Int: URL], labels: [Int: String]) -> [SubtitleTrack] {
        let built = urls.keys.sorted().compactMap { index -> (track: SubtitleTrack, raw: String)? in
            guard let url = urls[index] else { return nil }
            let format = url.pathExtension.uppercased()
            let detail = format.isEmpty ? "External" : "\(format) · External"
            // Translate the filename-derived label ("zh.hi", "en.forced") into the
            // same naming tier the Jellyfin path uses: localized language name +
            // SDH/forced flags. Labels with no recognised tokens ("Default", a
            // release-group tag) pass through verbatim. The language tag also
            // makes SMB sidecars visible to remembered-language matching.
            let raw = labels[index] ?? "Subtitle \(index + 1)"
            let info = SubtitleLabelInfo(label: raw)
            let track = SubtitleTrack(
                id: .jellyfinStream(index),
                displayName: info.displayName(fallback: raw),
                languageCode: info.languageTags.first,
                isForced: info.isForced,
                detailLabel: detail,
                isExternal: true,
                isSDH: info.isSDH
            )
            return (track, raw)
        }
        // Ambiguity guard: translation can collapse distinct labels onto one menu
        // row ("en" and "en.full" both read "English") — when name AND detail
        // collide, those tracks fall back to their raw labels; a pretty name the
        // user can't tell apart is worse than the filename tag it replaced.
        let rowCounts = Dictionary(
            built.map { (key: $0.track.displayName + "|" + ($0.track.detailLabel ?? ""), value: 1) },
            uniquingKeysWith: +
        )
        return built.map { track, raw in
            guard track.displayName != raw,
                  rowCounts[track.displayName + "|" + (track.detailLabel ?? ""), default: 0] > 1
            else { return track }
            return SubtitleTrack(
                id: track.id,
                displayName: raw,
                languageCode: track.languageCode,
                isForced: track.isForced,
                detailLabel: track.detailLabel,
                isExternal: track.isExternal,
                isSDH: track.isSDH
            )
        }
    }

    /// The audio menu of a Jellyfin transcode: every audio stream the server lists. The stream
    /// copies the codecs in `copied` and encodes the rest to AAC. `heard` is the channel count
    /// the engine reported for each stream index it has played in this film.
    static func transcodeAudioTracks(
        streams: [MediaStreamInfo], copied: Set<String>, heard: [Int: Int]
    ) -> [AudioTrack] {
        let audio = streams.filter { $0.kind == .audio }
        func isTranscode(_ stream: MediaStreamInfo) -> Bool { !copied.contains((stream.codec ?? "").lowercased()) }
        let widest = audio.lazy.filter { isTranscode($0) && ($0.channels ?? 0) > 6 }.compactMap { heard[$0.index] }.first
        return audio.map { stream in
            let isTranscode = isTranscode(stream)
            return AudioTrack(
                id: .jellyfinStream(stream.index),
                displayName: stream.menuLabel,
                languageCode: stream.language,
                detailLabel: stream.trackDetailLabel,
                isTranscode: isTranscode,
                transcodeTarget: isTranscode ? "AAC" : nil,
                transcodeChannels: isTranscode
                    ? heard[stream.index] ?? transcodeChannels(of: stream.channels, widest: widest) : nil
            )
        }
    }

    /// How many channels a Jellyfin server encodes a track of `source` channels to, under this
    /// app's cap of eight. Up to 5.1 the server's rule is fixed: it keeps the count, fills 5.0
    /// to 5.1, and mixes three or four channels down to stereo. Past 5.1 it depends on the
    /// server's AAC encoder, which stops at 5.1 or at 7.1; `widest` is what this server
    /// delivered for another such track, and without it the count is not known.
    static func transcodeChannels(of source: Int?, widest: Int?) -> Int? {
        guard let source, source > 0 else { return nil }
        switch source {
        case 1, 2, 6: return source
        case 3, 4: return 2
        case 5: return 6
        default: return widest
        }
    }

    /// The audio menu of a file from a share: the engine's rows, each with what the delivery
    /// read of its track and named as `TrackDisplay.audioName` says, and a row that cannot be
    /// picked for each track the delivery left out, where the file has it.
    ///
    /// A row is matched to its track by place: AVPlayer lists a playlist's audio tracks in the
    /// playlist's order, which is the order the delivery lists them in, under their languages
    /// and not their names. When the engine lists another number of tracks than the delivery
    /// put in the playlist, no row is matched and every row stays as the engine gave it.
    static func fileAudioTracks(engineTracks: [AudioTrack], delivery: DeliveryFacts?) -> [AudioTrack] {
        let streams = (delivery?.streams ?? [])
            .compactMap { stream in stream.audio.map { (handling: stream.handling, audio: $0) } }
        let delivered = streams.filter { $0.handling != .leftOut }
        func detail(_ audio: DeliveryFacts.Stream.Audio) -> String? {
            TrackDisplay.audioDetail(codec: audio.codec, profile: audio.profile, channels: audio.channels)
        }
        func name(_ audio: DeliveryFacts.Stream.Audio) -> String? {
            TrackDisplay.audioName(title: audio.title, language: audio.language)
        }
        let rows: [(place: Int?, track: AudioTrack)] = delivered.count == engineTracks.count
            ? zip(engineTracks, delivered).map { track, stream in
                let target: String? = if case .converted(let codec) = stream.handling { codec.uppercased() } else { nil }
                return (stream.audio.stream, AudioTrack(
                    id: track.id, displayName: name(stream.audio) ?? track.displayName, languageCode: track.languageCode,
                    detailLabel: detail(stream.audio), isTranscode: target != nil, transcodeTarget: target,
                    transcodeChannels: target == nil ? nil : stream.audio.channels))
            }
            : engineTracks.map { (nil, $0) }
        return streams.filter { $0.handling == .leftOut }.map(\.audio).sorted { $0.stream < $1.stream }.reduce(into: rows) { rows, audio in
            let place = streams.count { $0.audio.stream < audio.stream }
            let row = AudioTrack(
                id: .fileStream(audio.stream),
                displayName: name(audio) ?? "Audio \(place + 1)",
                languageCode: audio.language, detailLabel: detail(audio), isUnsupported: true)
            let next = rows.firstIndex { ($0.place ?? -1) > audio.stream } ?? rows.endIndex
            rows.insert((audio.stream, row), at: next)
        }.map(\.track)
    }

    /// The text subtitles stored in the played file, as rows the app draws itself. A row is
    /// named as `TrackDisplay.subtitleName` says, else by its place among them.
    static func fileSubtitleTracks(_ subtitles: [FileSubtitle]) -> [SubtitleTrack] {
        subtitles.enumerated().map { place, subtitle in
            let marks = TrackDisplay.subtitleMarks(inTitle: subtitle.title)
            let format = TrackDisplay.subtitleFormatName(subtitle.format == .ass ? "ass" : "subrip")
            return SubtitleTrack(
                id: .fileStream(subtitle.stream),
                displayName: TrackDisplay.subtitleName(title: subtitle.title, language: subtitle.language)
                    ?? "Subtitle \(place + 1)",
                languageCode: subtitle.language,
                isForced: subtitle.isForced || marks.isForced,
                detailLabel: [format, "Embedded"].compactMap(\.self).joined(separator: " · "),
                isExternal: false,
                isSDH: subtitle.isHearingImpaired || marks.isSDH
            )
        }
    }

    /// Maps a server subtitle stream to a menu `SubtitleTrack` with a `.jellyfinStream` id
    /// (fed straight back to the server as `SubtitleStreamIndex` / to the sidecar loader).
    /// Shared by the transcode menu (all text subs, plus opt-in image subs) and the
    /// direct-play external-subs append (external TEXT only — `externalSubtitleTracks`
    /// filters image subs out before this ever sees one) so the two never drift in how
    /// a track is labeled.
    static func subtitleTrack(from stream: MediaStreamInfo) -> SubtitleTrack {
        // Image subs only ever reach here via the transcode menu, where picking one
        // burns it into the video server-side instead of playing as "Embedded"/
        // "External" — the format alone is the detail line (what it's made of);
        // the "Burn-in" badge (below, `isBurnedIn`) carries the consequence, same
        // split as the audio menu's codec detail + "→ AAC" transcode badge.
        let detail = stream.isImageSubtitle
            ? TrackDisplay.subtitleFormatName(stream.codec)
            : stream.trackDetailLabel
        return SubtitleTrack(
            id: .jellyfinStream(stream.index),
            displayName: stream.menuLabel,
            languageCode: stream.language,
            isForced: stream.isForced || TrackDisplay.subtitleMarks(inTitle: stream.title).isForced,
            detailLabel: detail,
            isExternal: stream.isExternal,
            isSDH: stream.isHearingImpaired || TrackDisplay.subtitleMarks(inTitle: stream.title).isSDH,
            isBurnedIn: stream.isImageSubtitle
        )
    }
}
