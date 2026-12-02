#if DEBUG
import Foundation
import ParallaxCore
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

/// Everything the player's debug panel says: how the stream reaches AVPlayer and why, what
/// became of each stream, how long the open took, what the engine and the bridge are doing now,
/// and what looks wrong.
public nonisolated struct PlaybackDebugPanel: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        /// Its place in its section.
        public let id: Int
        public let label: String
        public let value: String
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public var id: String { title }
        public let title: String
        public let rows: [Row]

        fileprivate init?(_ title: String, _ rows: [(String, String?)]) {
            let shown = rows.compactMap { label, value in value.map { (label, $0) } }
            guard !shown.isEmpty else { return nil }
            self.title = title
            self.rows = shown.enumerated().map { Row(id: $0.offset, label: $0.element.0, value: $0.element.1) }
        }
    }

    public static let title = "Playback"
    public static let reasonLabel = "Not direct because"
    public static let problemsTitle = "Problems"
    public static let engineTitle = "AVPlayer state"

    /// One sentence: the route, and what is converted on the way.
    public let verdict: String
    /// Why the stream is not the file as stored. Nil when it is, or nobody said.
    public let reason: String?
    public let sections: [Section]
    /// Empty when nothing looks wrong.
    public let problems: [String]
    /// The raw state, which the panel keeps folded.
    public let engine: [Row]

    enum Source: Sendable {
        case opening
        /// Nil for a file whose delivery said nothing of itself.
        case file(DeliveryFacts?)
        case jellyfin(ResolvedPlayback, TranscodeDelivery?, probeExhausted: Bool)
    }

    struct Inputs: Sendable {
        var source: Source
        var open: OpenRecord?
        var startupMillis: Int?
        var engine: PlaybackDebugInfo = .empty
        var bridge: BridgeActivity?
        var audio: AudioTrack?
        var subtitle: SubtitleTrack?
        var serverBurnsInSubtitle = false
        /// The app draws the selected subtitle, so AVPlayer showing none is expected.
        var drawsSubtitlesItself = false
        var sidecar: SidecarSubtitleInfo?
    }

    init(_ inputs: Inputs) {
        verdict = Self.verdict(of: inputs.source)
        reason = Self.reason(of: inputs.source)
        sections = [
            Section("Streams", Self.streams(inputs)),
            Section("Open", Self.open(inputs)),
            Section("Now", Self.now(inputs.engine)),
            Section("Bridge", inputs.bridge.map(Self.bridge) ?? []),
            Section("Subtitles", Self.subtitles(inputs)),
        ].compactMap { $0 }
        problems = [Self.subtitleProblem(inputs)].compactMap { $0 } + inputs.engine.errorLogTail
        let engine = inputs.engine
        let state: [(String, String?)] = [
            ("Item", engine.itemStatus),
            ("Playhead", engine.playheadSeconds.map(Self.seconds)),
            ("Buffered ranges", engine.loadedRanges.isEmpty ? nil : engine.loadedRanges.joined(separator: ", ")),
        ] + engine.accessLogTail.enumerated().map { ("Request \($0.offset + 1)", $0.element) }
        self.engine = Section(Self.engineTitle, state)?.rows ?? []
    }

    /// A bridged film with converted audio, for the panel's `#Preview`.
    public static var previewBridged: PlaybackDebugPanel {
        PlaybackDebugPanel(Inputs(
            source: .file(DeliveryFacts(bridgedBecause: .container(.mkv), streams: [
                .init(kind: .video, codec: "hevc", handling: .copied),
                .init(kind: .audio, codec: "dts", handling: .converted(to: "flac")),
                .init(kind: .audio, codec: "truehd", handling: .leftOut),
            ])),
            open: OpenRecord(total: .milliseconds(1840), resolve: .milliseconds(1210), load: .milliseconds(630), route: .smb, origin: .tap),
            startupMillis: 630,
            engine: PlaybackDebugInfo(
                presentationWidth: 3840, presentationHeight: 2160, renderedFrameRate: 23.976,
                indicatedBitrate: 24_000_000, observedBitrate: 61_500_000, droppedVideoFrames: 0,
                bufferedSeconds: 18.4, playheadSeconds: 1920.2, loadedRanges: ["1918.0–1938.6"],
                itemStatus: "ready", selectedAudible: "English", transportState: "playing", stallCount: 1,
                bytesTransferred: 912 << 20, errorLogTail: ["CoreMediaErrorDomain -12889 @v-41.m4s: no response"],
                accessLogTail: ["v.m3u8 reqs=214 bytes=956301312 ibr=24000000 start=0s"]),
            bridge: BridgeActivity(
                requests: 431, dropped: 2, bytesServed: 912 << 20, bytesRead: 958 << 20,
                worstFirstByte: .milliseconds(184), slowestConversion: 6.2, medianConversion: 11.8,
                lowestHeadroom: 1_412 << 20)))
    }

    // MARK: - Verdict

    private static func verdict(of source: Source) -> String {
        switch source {
        case .opening:
            return "Opening"
        case .file(nil):
            return "A file from a share"
        case .file(let facts?):
            guard facts.bridgedBecause != nil else { return "Direct: AVPlayer reads the file as stored" }
            let converted = facts.streams.compactMap { stream -> String? in
                guard case .converted(let codec) = stream.handling else { return nil }
                return "\(stream.kind == .video ? "video" : "audio") converted to \(codec.uppercased())"
            }
            let leftOut = facts.streams.count { $0.handling == .leftOut }
            let omission = leftOut == 0 ? "" : ", \(leftOut) audio left out"
            return converted.isEmpty
                ? "Bridged: repackaged on this device, nothing converted" + omission
                : "Bridged: \(converted.joined(separator: ", ")) on this device" + omission
        case .jellyfin(let resolved, let delivery, let probeExhausted):
            guard resolved.method == .transcode else { return "Direct Play: the server sends the file as stored" }
            guard let delivery else {
                return probeExhausted
                    ? "Transcode: the server did not say what it converts"
                    : "Transcode: asking the server what it converts"
            }
            let audio = delivery.audioCodec ?? "another codec"
            let video = delivery.videoCodec ?? "another codec"
            switch (delivery.isVideoDirect, delivery.isAudioDirect) {
            case (true, true): return "Remux: the server repackages, nothing converted"
            case (true, false): return "Remux: the server copies video and converts audio to \(audio)"
            case (false, true): return "Transcode: the server converts video to \(video)"
            case (false, false): return "Transcode: the server converts video to \(video) and audio to \(audio)"
            }
        }
    }

    private static func reason(of source: Source) -> String? {
        switch source {
        case .opening, .file(nil):
            return nil
        case .file(let facts?):
            return facts.bridgedBecause?.description
        case .jellyfin(let resolved, let delivery, _):
            guard resolved.method == .transcode else { return nil }
            let reasons = delivery.map(\.transcodeReasons).flatMap { $0.isEmpty ? nil : $0 } ?? resolved.transcodeReasons
            return reasons.isEmpty ? nil : reasons.joined(separator: ", ")
        }
    }

    // MARK: - Sections

    private static func streams(_ inputs: Inputs) -> [(String, String?)] {
        let engine = inputs.engine
        let decoding: String? = engine.presentationWidth.flatMap { width in
            engine.presentationHeight.flatMap { height in
                joined(["\(width)×\(height)", engine.renderedFrameRate.map(framesPerSecond)])
            }
        }
        let playing: [(String, String?)] = [("Decoding", decoding), ("Audio playing", engine.selectedAudible)]
        switch inputs.source {
        case .opening, .file(nil):
            return playing
        case .file(let facts?):
            return facts.streams.map { stream in
                let handling = switch stream.handling {
                case .copied: "copied"
                case .converted(let codec): "converted to \(codec.uppercased())"
                case .leftOut: "left out"
                }
                return (stream.kind == .video ? "Video" : "Audio", "\(stream.codec), \(handling)")
            } + playing
        case .jellyfin(let resolved, _, _):
            let selected = inputs.audio?.id.jellyfinStreamIndex
            return resolved.mediaStreams.compactMap { stream -> (String, String?)? in
                switch stream.kind {
                case .video:
                    let size = stream.width.flatMap { width in stream.height.map { "\(width)×\($0)" } }
                    return ("Video", joined([
                        joined([stream.codec, stream.profile], by: " "), size,
                        stream.frameRate.map(framesPerSecond), stream.bitDepth.map { "\($0)-bit" },
                        stream.videoRangeType ?? stream.videoRange, stream.colorSpace,
                        stream.bitRate.map { bitrate(Double($0)) },
                    ]))
                case .audio:
                    return ("Audio \(stream.index)", joined([
                        stream.displayTitle ?? stream.language, stream.codec,
                        stream.channels.map { "\($0) ch" }, stream.sampleRate.map { "\($0 / 1000) kHz" },
                        stream.bitRate.map { bitrate(Double($0)) },
                        stream.index == selected ? "selected" : nil,
                    ]))
                default:
                    return nil
                }
            } + playing
        }
    }

    private static func open(_ inputs: Inputs) -> [(String, String?)] {
        let reload = inputs.startupMillis.map { "\($0) ms" }
        guard let open = inputs.open else { return [("First frame", reload)] }
        let load = SessionDiagnostics.millis(open.load)
        let rest = SessionDiagnostics.millis(open.total - open.resolve - open.load)
        let origin = switch open.origin {
        case .tap: "a tap"
        case .advance: "the next episode"
        case .retry: "a retry"
        }
        return [
            ("First frame", "\(SessionDiagnostics.millis(open.total)) ms"),
            ("Finding the stream", "\(SessionDiagnostics.millis(open.resolve)) ms"),
            ("Loading it", "\(load) ms"),
            ("Everything else", rest > 0 ? "\(rest) ms" : nil),
            ("Started by", origin),
            ("First frame after reload", inputs.startupMillis == load ? nil : reload),
        ]
    }

    private static func now(_ engine: PlaybackDebugInfo) -> [(String, String?)] {
        let network = joined([
            engine.observedBitrate.map { "\(bitrate($0)) observed" },
            engine.indicatedBitrate.map { "\(bitrate($0)) indicated" },
        ])
        return [
            ("Transport", engine.transportState),
            ("Buffer ahead", engine.bufferedSeconds.map(seconds)),
            ("Stalls", engine.stallCount.map(String.init)),
            ("Dropped frames", engine.droppedVideoFrames.map(String.init)),
            ("Network", network),
            ("Received", engine.bytesTransferred.map { bytes(Int($0)) }),
        ]
    }

    private static func bridge(_ activity: BridgeActivity) -> [(String, String?)] {
        let requests = activity.dropped == 0
            ? "\(activity.requests)"
            : "\(activity.requests), \(activity.dropped) dropped"
        let ratio = activity.bytesServed > 0
            ? String(format: " (%.2f× sent)", Double(activity.bytesRead) / Double(activity.bytesServed))
            : ""
        let conversion = activity.slowestConversion.flatMap { slowest in
            activity.medianConversion.map { String(format: "%.1f× at its slowest, %.1f× typical", slowest, $0) }
        }
        return [
            ("Requests", requests),
            ("Sent to AVPlayer", bytes(activity.bytesServed)),
            ("Read from source", bytes(activity.bytesRead) + ratio),
            ("Slowest first byte", activity.worstFirstByte.map { "\(SessionDiagnostics.millis($0)) ms" }),
            ("Conversion speed", conversion),
            ("Least memory left", activity.lowestHeadroom.map(bytes)),
        ]
    }

    private static func subtitles(_ inputs: Inputs) -> [(String, String?)] {
        let selected = inputs.subtitle?.id.jellyfinStreamIndex
        var rows: [(String, String?)] = []
        if case .jellyfin(let resolved, _, _) = inputs.source {
            let streams = resolved.mediaStreams.filter { $0.kind == .subtitle }
            rows += streams.map { stream in
                ("Subtitle \(stream.index)", joined([
                    stream.displayTitle ?? stream.language, stream.codec, stream.subtitleDeliveryMethod,
                    stream.isExternal ? "external" : nil, stream.isForced ? "forced" : nil,
                    stream.index == selected ? "selected" : nil,
                ]))
            }
            if let selected, let track = inputs.subtitle {
                let reported = streams.first { $0.index == selected }?.subtitleDeliveryMethod
                let asked = resolved.method == .transcode
                    ? queryValues(["SubtitleMethod", "SubtitleStreamIndex"], of: resolved.url) : []
                let burnIn = track.isBurnedIn
                    ? (inputs.serverBurnsInSubtitle ? "burning in" : "not burning in") : nil
                rows.append(("Server", joined(
                    [reported.map { "delivers as \($0)" }, asked.isEmpty ? nil : "asked for \(asked.joined(separator: " "))", burnIn])))
            }
        }
        if inputs.subtitle != nil || inputs.engine.selectedLegible != nil {
            rows.append(("Drawn by AVPlayer", inputs.engine.selectedLegible ?? "none"))
        }
        if let sidecar = inputs.sidecar {
            rows.append(("Drawn by Parallax", "\(sidecar.format) sidecar, \(bytes(sidecar.byteCount))"))
        }
        return rows
    }

    private static func subtitleProblem(_ inputs: Inputs) -> String? {
        guard let track = inputs.subtitle else { return nil }
        if track.isBurnedIn, track.id.jellyfinStreamIndex != nil, !inputs.serverBurnsInSubtitle {
            return "A burned-in subtitle is selected and the server is not burning it in, so none shows"
        }
        if inputs.drawsSubtitlesItself { return nil }
        if !inputs.engine.legibleOptions.isEmpty, inputs.engine.selectedLegible == nil {
            return "A subtitle is selected and AVPlayer shows none"
        }
        if case .jellyfin(let resolved, _, _) = inputs.source,
           resolved.mediaStreams.contains(where: { $0.kind == .subtitle && $0.subtitleDeliveryMethod?.lowercased() == "hls" }) {
            return "A subtitle is delivered in the HLS stream, where AVPlayer shows it out of sync"
        }
        return nil
    }

    // MARK: - Words for numbers

    private static func joined(_ parts: [String?], by separator: String = " · ") -> String? {
        let present = parts.compactMap { $0 }.filter { !$0.isEmpty }
        return present.isEmpty ? nil : present.joined(separator: separator)
    }

    private static func queryValues(_ keys: [String], of url: URL) -> [String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return keys.compactMap { key in items.first { $0.name == key }?.value.map { "\(key)=\($0)" } }
    }

    static func bitrate(_ bitsPerSecond: Double) -> String {
        bitsPerSecond >= 1_000_000
            ? String(format: "%.1f Mbps", bitsPerSecond / 1_000_000)
            : String(format: "%.0f kbps", bitsPerSecond / 1_000)
    }

    static func bytes(_ count: Int) -> String {
        switch count {
        case (1 << 30)...: String(format: "%.2f GB", Double(count) / Double(1 << 30))
        case (1 << 20)...: String(format: "%.1f MB", Double(count) / Double(1 << 20))
        default: "\(count >> 10) KB"
        }
    }

    private static func seconds(_ value: Double) -> String { String(format: "%.1f s", value) }
    private static func framesPerSecond(_ value: Double) -> String { String(format: "%.3g fps", value) }
}
#endif
