import Foundation
import CoreMedia
import JellyfinAPI
import os
import ParallaxCore

/// A track pick the player reports for server-side persistence — see
/// `PlaybackInfoService.rememberTrackSelection`.
public enum TrackSelectionUpdate: Sendable, Hashable {
    /// An audio track was chosen; `languageCode` is its tag in any dialect
    /// (ISO 639-2 "eng" or BCP-47 "en") — nil when the track carries none.
    case audio(languageCode: String?)
    /// A subtitle was chosen (`languageCode` as above) or turned off (nil).
    case subtitles(languageCode: String?)
}

/// Resolves a playable stream from Jellyfin and owns the progress-report
/// cadence. One per server (see PlaybackInfoServiceStore). Branches direct-play
/// vs transcode on `mediaSource.transcodingURL` — the server has final say.
public actor PlaybackInfoService {
    public static let ticksPerSecond: Int = 10_000_000

    private let client: JellyfinPlaybackClient

    private let elapsed: @Sendable () -> Duration
    private var cadence = ProgressCadence.started(ticks: 0, isPaused: false, at: .zero)

    public init(client: JellyfinPlaybackClient, clock: any Clock<Duration>) {
        self.client = client
        self.elapsed = clock.stopwatch()
    }

    // MARK: - Resolve

    /// Negotiates a playable stream for `item`. `selection` is nil on first play —
    /// the server then applies the user's own audio/subtitle language preferences —
    /// and carries the explicit picks on a re-resolve after a track switch.
    public func resolve(
        item: ItemID,
        capabilities: DeviceCapabilities,
        startTime: CMTime?,
        selection: StreamSelection? = nil
    ) async throws -> ResolvedPlayback {
        let startTimeTicks = startTime.map(Self.ticks(from:))
        let profile = DeviceProfileTranslator.deviceProfile(from: capabilities)

        let response: PlaybackInfoResponse
        do {
            response = try await client.playbackInfo(
                itemID: item.rawValue,
                profile: profile,
                startTimeTicks: startTimeTicks,
                selection: selection
            )
        } catch {
            throw ErrorMapping.thrown(from: error)
        }

        guard let source = response.mediaSources?.first else {
            throw AppError.unexpected(
                "PlaybackInfo returned no media sources for item \(item.rawValue)",
                underlying: nil
            )
        }

        let mediaSourceID = source.id ?? item.rawValue
        let playSessionID = response.playSessionID ?? ""
        // Jellyfin keeps ffprobe's comma lists: "mov,mp4,m4a,3gp,3g2,mj2", "mkv,webm".
        let container = source.container?
            .split(separator: ",")
            .lazy
            .compactMap { Container(rawValue: String($0)) }
            .first
        let videoCodec = Self.firstCodec(in: source, type: .video).flatMap(VideoCodec.init(identifier:))
        let audioCodec = Self.firstCodec(in: source, type: .audio).flatMap(AudioCodec.init(identifier:))
        let runtime = source.runTimeTicks.map { Self.cmTime(fromTicks: $0) }

        let method: PlaybackMethod
        let url: URL?
        if let transcodingURL = source.transcodingURL {
            // Server decided to transcode. Its URL already carries ApiKey.
            method = .transcode
            url = client.transcodeURL(relativePath: transcodingURL)
        } else {
            // No server transcode: our device profile only advertises AVKit-native
            // containers + codecs for direct playback, so a non-transcode source is
            // directly playable. Serve it raw (static=true). AVPlayer requires HTTP
            // byte-range support for progressive playback, which the raw file
            // provides but Jellyfin's on-the-fly remux (static=false) does not — the
            // remux answers 200/chunked, which AVFoundation rejects
            // (NSOSStatusErrorDomain -12939 → AVFoundationErrorDomain -11850). True
            // remux/transcode is delivered as HLS via transcodingURL (handled above),
            // never the progressive static=false endpoint.
            method = .directPlay
            url = client.streamURL(
                StreamRequest(
                    itemID: item.rawValue,
                    container: source.container ?? "mp4",
                    mediaSourceID: mediaSourceID,
                    playSessionID: playSessionID,
                    startTimeTicks: startTimeTicks ?? 0,
                    isStatic: true
                )
            )
        }

        guard let url else {
            throw AppError.unexpected(
                "PlaybackInfo could not build a stream URL for item \(item.rawValue)",
                underlying: nil
            )
        }

        // Diagnostic: what are we actually handing the engine? video
        // profile + bit depth distinguish a decodable stream from one the
        // device/simulator can't handle (e.g. 10-bit H.264 where the probe
        // decoded no frame of it), and `method` shows direct-play vs HLS. URL is
        // hashed because it embeds ApiKey.
        let videoStream = source.mediaStreams?.first(where: { $0.type == .video })
        Log.playback.info(
            """
            resolve item=\(item.rawValue, privacy: .public) \
            method=\(String(describing: method), privacy: .public) \
            sentMaxBitrate=\(profile.maxStreamingBitrate ?? -1, privacy: .public) \
            container=\(source.container ?? "nil", privacy: .public) \
            video=\(videoStream?.codec ?? "nil", privacy: .public)/\(videoStream?.profile ?? "nil", privacy: .public) \
            bitDepth=\(videoStream?.bitDepth.map(String.init) ?? "nil", privacy: .public) \
            res=\(videoStream?.width ?? 0, privacy: .public)x\(videoStream?.height ?? 0, privacy: .public) \
            audio=\(Self.firstCodec(in: source, type: .audio) ?? "nil", privacy: .public) \
            url=\(url.absoluteString, privacy: .private(mask: .hash))
            """
        )

        let streams = Self.mediaStreamInfos(from: source)
        let subtitleURLs = Self.subtitleStreamURLs(
            streams: streams,
            itemID: item.rawValue,
            mediaSourceID: mediaSourceID,
            client: client
        )

        return ResolvedPlayback(
            itemID: item.rawValue,
            url: url,
            method: method,
            container: container,
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            mediaSourceID: mediaSourceID,
            playSessionID: playSessionID,
            runtime: runtime,
            startTime: startTime,
            mediaStreams: streams,
            defaultAudioStreamIndex: source.defaultAudioStreamIndex,
            defaultSubtitleStreamIndex: await defaultSubtitleStreamIndex(source: source, streams: streams),
            subtitleStreamURLs: subtitleURLs,
            transcodeReasons: Self.transcodeReasons(from: source.transcodingURL)
        )
    }

    /// The server's own default, or a client-side stand-in when it picked none.
    ///
    /// Jellyfin resolves `SubtitleLanguagePreference` in two vocabularies that
    /// never bridge (see `JellyfinLanguageTag`): a stored alpha-3 "zho" only
    /// matches DASHLESS stream tags, so a library whose externals are tagged
    /// `zh-Hans` gets no default at all. We re-run the intent client-side across
    /// dialects. One extra GET, only when there is something to rescue; the
    /// configuration is read fresh for the same reason the write-back path
    /// re-reads it (another client may have changed it since).
    private func defaultSubtitleStreamIndex(
        source: MediaSourceInfo,
        streams: [MediaStreamInfo]
    ) async -> Int? {
        if let serverDefault = source.defaultSubtitleStreamIndex { return serverDefault }
        let candidates = streams.filter { $0.kind == .subtitle && !$0.isImageSubtitle && !$0.isForced }
        guard !candidates.isEmpty else { return nil }

        let configuration: UserConfiguration
        do {
            configuration = try await client.currentUserConfiguration()
        } catch {
            Log.playback.error("defaultSubtitleStreamIndex config fetch failed: \(error.localizedDescription)")
            return nil
        }
        guard configuration.subtitleMode == .always,
              let preference = configuration.subtitleLanguagePreference, !preference.isEmpty
        else { return nil }

        let matching = candidates.filter { TrackLanguage.matches($0.language, preference) }
        // A script-carrying preference ("zh-Hans") is a Simplified-vs-Traditional
        // request, not just "Chinese" — honor it before stream order.
        if let script = TrackLanguage.script(preference),
           let exact = matching.first(where: { TrackLanguage.script($0.language) == script }) {
            return exact.index
        }
        return matching.first?.index
    }

    /// Builds an authed sidecar URL per TEXT subtitle stream. Image subs (PGS/VobSub)
    /// are skipped — they're not sidecars, the server burns them into the video
    /// instead (`DeviceProfileTranslator` declares `.encode` for them). Text subs are
    /// fetched + rendered client-side to dodge the in-manifest WebVTT drift; image
    /// subs still appear in `mediaStreams` below (unfiltered) so the transcode menu
    /// can offer them as an opt-in burn-in pick.
    ///
    /// Formats the client renderer ingests natively are requested VERBATIM: the
    /// server's conversion runs through ffmpeg, which strips ASS styling/positioning
    /// (and SRT `{\an8}` placement) on the way to VTT — the original bytes are the
    /// only ones that still carry what the subtitle author wrote. Everything else
    /// falls back to the server's VTT conversion.
    private static func subtitleStreamURLs(
        streams: [MediaStreamInfo],
        itemID: String,
        mediaSourceID: String,
        client: JellyfinPlaybackClient
    ) -> [Int: URL] {
        var map: [Int: URL] = [:]
        for stream in streams where stream.kind == .subtitle && !stream.isImageSubtitle {
            if let url = client.subtitleStreamURL(
                itemID: itemID,
                mediaSourceID: mediaSourceID,
                streamIndex: stream.index,
                format: Self.sidecarFormat(for: stream.codec)
            ) {
                map[stream.index] = url
            }
        }
        return map
    }

    /// The wire format to request for a text subtitle stream, by its source codec.
    /// `subrip` is Jellyfin's name for SRT streams; the extension the endpoint
    /// expects is still `srt`.
    private static func sidecarFormat(for codec: String?) -> String {
        switch codec?.lowercased() {
        case "ass": "ass"
        case "ssa": "ssa"
        case "srt", "subrip": "srt"
        default: "vtt"
        }
    }

    /// Parses the `TranscodeReasons` query item the server appends to the
    /// transcoding URL (comma-separated). Reads the source's `transcodingURL`
    /// string directly — the authoritative value, before the client rebuilds the
    /// final URL. Empty for direct-play or when the server didn't include it —
    /// best-effort diagnostic, never load-bearing.
    private static func transcodeReasons(from transcodingURL: String?) -> [String] {
        guard let transcodingURL,
              let raw = URLComponents(string: transcodingURL)?
                .queryItems?.first(where: { $0.name == "TranscodeReasons" })?.value
        else { return [] }
        return raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Maps the source's `MediaStream`s to neutral `MediaStreamInfo`, dropping
    /// streams without an index (no stable identity / not server-selectable).
    private static func mediaStreamInfos(from source: MediaSourceInfo) -> [MediaStreamInfo] {
        (source.mediaStreams ?? []).compactMap { stream in
            guard let index = stream.index else { return nil }
            return MediaStreamInfo(
                index: index,
                kind: kind(from: stream.type),
                displayTitle: stream.displayTitle,
                title: stream.title,
                language: stream.language,
                codec: stream.codec,
                channels: stream.channels,
                isExternal: stream.isExternal ?? false,
                isForced: stream.isForced ?? false,
                isDefault: stream.isDefault ?? false,
                isHearingImpaired: stream.isHearingImpaired ?? false,
                profile: stream.profile,
                bitDepth: stream.bitDepth,
                width: stream.width,
                height: stream.height,
                anamorphicAspectRatio: anamorphicAspectRatio(of: stream),
                videoRange: stream.videoRange?.rawValue,
                videoRangeType: stream.videoRangeType?.rawValue,
                colorSpace: stream.colorSpace,
                bitRate: stream.bitRate,
                frameRate: Self.roundedFrameRate(stream.realFrameRate ?? stream.averageFrameRate),
                sampleRate: stream.sampleRate,
                subtitleDeliveryMethod: stream.deliveryMethod?.rawValue
            )
        }
    }

    /// Jellyfin writes the shape as "16:9". It rounds a square-pixel film's to a common one, 1920×816
    /// to "2.35:1", so the shape counts only where the size alone cannot give it.
    private static func anamorphicAspectRatio(of stream: MediaStream) -> Double? {
        guard stream.isAnamorphic == true,
              let sides = stream.aspectRatio?.split(separator: ":").compactMap({ Double($0) }), sides.count == 2
        else { return nil }
        return sides[0] / sides[1]
    }

    /// Rounds a frame rate to 3 decimals so 23.976 / 59.94 display cleanly
    /// (a raw `Float`→`Double` widen leaves 23.97599983…).
    private static func roundedFrameRate(_ value: Float?) -> Double? {
        guard let value else { return nil }
        return (Double(value) * 1000).rounded() / 1000
    }

    private static func kind(from type: MediaStreamType?) -> MediaStreamInfo.Kind {
        switch type {
        case .video: return .video
        case .audio: return .audio
        case .subtitle: return .subtitle
        default: return .other
        }
    }

    // MARK: - Tick helpers

    /// Converts a `CMTime` position to Jellyfin's 100-nanosecond ticks. Public
    /// so the app's view model reports progress through the one canonical
    /// conversion instead of re-deriving `seconds * ticksPerSecond` inline.
    public static func ticks(from time: CMTime) -> Int {
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int((seconds * Double(ticksPerSecond)).rounded())
    }

    static func cmTime(fromTicks ticks: Int) -> CMTime {
        CMTime(value: CMTimeValue(ticks), timescale: CMTimeScale(ticksPerSecond))
    }

    private static func firstCodec(in source: MediaSourceInfo, type: MediaStreamType) -> String? {
        source.mediaStreams?.first(where: { $0.type == type })?.codec
    }

    // MARK: - Progress reporting

    public func reportStart(_ beat: ProgressBeat) async {
        cadence = .started(ticks: beat.positionTicks, isPaused: beat.isPaused, at: elapsed())
        let info = stateInfo(from: beat)
        await send("reportStart") { try await self.client.reportStart(info) }
    }

    /// Throttled to one in 10 s on the injected clock; a pause flip or a seek reports at once.
    public func reportProgress(_ beat: ProgressBeat) async {
        let (sends, next) = cadence.admitting(ticks: beat.positionTicks, isPaused: beat.isPaused, at: elapsed())
        cadence = next
        guard sends else { return }
        let info = stateInfo(from: beat)
        await send("reportProgress") { try await self.client.reportProgress(info) }
    }

    public func reportStopped(_ beat: ProgressBeat) async {
        let info = PlaybackStopInfo(
            itemID: beat.itemID,
            mediaSourceID: beat.mediaSourceID,
            playSessionID: beat.playSessionID,
            positionTicks: beat.positionTicks
        )
        await send("reportStopped") { try await self.client.reportStopped(info) }
    }

    /// Kills the session's active transcode job. Non-fatal like the reports —
    /// a failed kill must never block the replacement stream; the abandoned job
    /// then just dies with the session server-side (slower, but not wrong).
    public func stopEncoding(playSessionID: String) async {
        await send("stopEncoding") { try await self.client.stopEncoding(playSessionID: playSessionID) }
    }

    /// Resets the server's 60s idle kill timer for the session's transcode job.
    /// Non-fatal — a dropped ping just risks the idle kill it exists to prevent.
    public func pingSession(playSessionID: String) async {
        await send("pingSession") { try await self.client.pingSession(playSessionID: playSessionID) }
    }

    // MARK: - Delivery probe (copy vs re-encode)

    /// One-shot probe of the live session's copy-vs-reencode delivery — see
    /// `JellyfinPlaybackClient.transcodingDelivery`. Nil covers both "no transcode job yet" and a
    /// failed probe: the caller retries either way and keeps its seek strategy conservative.
    public func transcodingDelivery(playSessionID: String) async -> TranscodeDelivery? {
        do {
            return try await client.transcodingDelivery(playSessionID: playSessionID)
        } catch {
            Log.playback.error("transcodingDelivery failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Track language preference write-back

    /// Persists a track pick into the user's server-side language preferences,
    /// so the NEXT play (on any client) defaults to it — the server folds these
    /// into every PlaybackInfo's default stream indices. Official clients never
    /// write these back (jellyfin-web only reads them); we do, gated on the
    /// user's own Remember-Selections switches so an explicit opt-out holds.
    ///
    /// Non-fatal like the reports: preference persistence must never disturb
    /// playback. The configuration is fetched FRESH on every write — the update
    /// endpoint replaces the whole object, so posting a session-old cache would
    /// silently revert settings the user changed from another client meanwhile.
    /// Track picks are rare; the extra GET is noise.
    public func rememberTrackSelection(_ update: TrackSelectionUpdate) async {
        // An audio track with no usable language tag can never move the
        // preference — skip the config round-trip entirely. (A nil SUBTITLE
        // language is meaningful: it persists subtitles-off.)
        if case .audio(let languageCode) = update,
           TrackLanguage.normalized(languageCode) == nil { return }

        await send("rememberTrackSelection") {
            var config = try await self.client.currentUserConfiguration()

            switch update {
            case .audio(let languageCode):
                guard config.isRememberAudioSelections ?? true else { return }
                guard let language = TrackLanguage.normalized(languageCode),
                      TrackLanguage.normalized(config.audioLanguagePreference) != language
                else { return }
                config.audioLanguagePreference = language

            case .subtitles(let languageCode):
                guard config.isRememberSubtitleSelections ?? true else { return }
                if let language = JellyfinLanguageTag.preferenceValue(for: languageCode) {
                    let sameLanguage = config.subtitleLanguagePreference?.lowercased() == language.lowercased()
                    // Mode escalates only out of None (subs would otherwise
                    // never auto-show again); an explicit Default/Smart/
                    // OnlyForced stays the user's call.
                    let needsMode = config.subtitleMode == SubtitlePlaybackMode.none || config.subtitleMode == nil
                    guard !sameLanguage || needsMode else { return }
                    config.subtitleLanguagePreference = language
                    if needsMode { config.subtitleMode = .always }
                } else {
                    // Subtitles turned off → off by default next time.
                    guard config.subtitleMode != SubtitlePlaybackMode.none else { return }
                    config.subtitleMode = SubtitlePlaybackMode.none
                }
            }

            try await self.client.updateUserConfiguration(config)
        }
    }

    // MARK: - Body translation + named non-fatal send

    private func stateInfo(from beat: ProgressBeat) -> PlaybackStateInfo {
        PlaybackStateInfo(
            isPaused: beat.isPaused,
            itemID: beat.itemID,
            mediaSourceID: beat.mediaSourceID,
            playMethod: Self.playMethod(from: beat.method),
            playSessionID: beat.playSessionID,
            positionTicks: beat.positionTicks
        )
    }

    private static func playMethod(from method: PlaybackMethod) -> PlayMethod {
        switch method {
        case .directPlay: return .directPlay
        case .transcode: return .transcode
        }
    }

    // Named non-fatal policy: a thrown SDK request error is logged and
    // swallowed so a flaky report never tears down playback. The label names
    // the report so the swallowed failure is still traceable in the log.
    private func send(_ label: String, _ work: () async throws -> Void) async {
        do {
            try await work()
        } catch {
            Log.playback.error("\(label) failed: \(error.localizedDescription)")
        }
    }
}

/// Which progress beats reach the server: one in every 10 s, and at once a beat that flips pause
/// or follows a seek. Nothing tells the service a seek happened, so a seek is a position the time
/// since the last beat cannot explain: behind it, or further ahead than the fastest speed plays.
struct ProgressCadence: Equatable {
    static let window: Duration = .seconds(10)
    /// The fastest speed the player offers.
    static let fastestRate = 2
    /// How far a beat may stray from its time and still not be a seek.
    static let slack: Duration = .seconds(1)

    struct Beat: Equatable {
        let ticks: Int
        let at: Duration
    }

    /// When the last progress beat went out; nil since a start, so the first one always goes out.
    let lastSentAt: Duration?
    let isPaused: Bool
    let lastSeen: Beat

    static func started(ticks: Int, isPaused: Bool, at now: Duration) -> ProgressCadence {
        ProgressCadence(lastSentAt: nil, isPaused: isPaused, lastSeen: Beat(ticks: ticks, at: now))
    }

    func admitting(ticks: Int, isPaused: Bool, at now: Duration) -> (sends: Bool, next: ProgressCadence) {
        let sends = isPaused != self.isPaused
            || lastSentAt.map { now - $0 >= Self.window } ?? true
            || Self.isSeek(from: lastSeen, to: Beat(ticks: ticks, at: now))
        let next = ProgressCadence(
            lastSentAt: sends ? now : lastSentAt, isPaused: isPaused, lastSeen: Beat(ticks: ticks, at: now)
        )
        return (sends, next)
    }

    static func isSeek(from last: Beat, to beat: Beat) -> Bool {
        let moved = Duration.nanoseconds(Int64(beat.ticks - last.ticks) * 100)
        let furthest = (beat.at - last.at) * fastestRate + slack
        return moved < .zero - slack || moved > furthest
    }
}
