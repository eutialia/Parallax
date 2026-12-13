import Foundation
import ParallaxCore

/// What became of a file on its way to AVPlayer, stream by stream.
public struct DeliveryFacts: Sendable, Equatable {
    public struct Stream: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case video, audio }

        public enum Handling: Sendable, Equatable {
            /// Byte for byte.
            case copied
            /// Decoded and encoded again on the device, as the codec named: "hevc", "flac".
            case converted(to: String)
            /// Not delivered. Only audio is ever left out.
            case leftOut
        }

        /// What the bridge read of an audio stream, for the player's audio menu.
        public struct Audio: Sendable, Equatable {
            /// The stream's place in the file.
            public let stream: Int
            /// The file's own title for the track.
            public let title: String?
            public let language: String?
            /// libavcodec's name for the codec, and for its profile when it has one: "dts" and
            /// "DTS-HD MA".
            public let codec: String
            public let profile: String?
            /// Nil when the file does not say.
            public let channels: Int?

            public init(stream: Int, title: String?, language: String?, codec: String, profile: String?, channels: Int?) {
                self.stream = stream
                self.title = title
                self.language = language
                self.codec = codec
                self.profile = profile
                self.channels = channels
            }
        }

        public let kind: Kind
        /// As the file names it: "h264", "dts DTS-HD MA".
        public let codec: String
        public let handling: Handling
        /// Nil for video, and for the audio of a file AVPlayer reads as stored.
        public let audio: Audio?

        public init(kind: Kind, codec: String, handling: Handling, audio: Audio? = nil) {
            self.kind = kind
            self.codec = codec
            self.handling = handling
            self.audio = audio
        }
    }

    /// Why AVPlayer does not read the file's own bytes. Nil when it does.
    public let bridgedBecause: Unplayable?
    /// The video stream, then the audio streams delivered in file order, then those left out.
    public let streams: [Stream]

    public init(bridgedBecause: Unplayable?, streams: [Stream]) {
        self.bridgedBecause = bridgedBecause
        self.streams = streams
    }
}

extension DeliveryFacts {
    /// A file AVPlayer reads as stored. The probe names the codecs of an MP4 or MOV.
    init(served probe: MediaProbeResult) {
        var streams: [Stream] = []
        if case .known(let codec) = probe.videoCodec {
            streams.append(Stream(kind: .video, codec: codec.rawValue, handling: .copied))
        }
        if case .known(let codecs) = probe.audioCodecs {
            streams += codecs.map { Stream(kind: .audio, codec: $0.rawValue, handling: .copied) }
        }
        self.init(bridgedBecause: nil, streams: streams)
    }

    init(bridging plan: BridgePlan, because reason: Unplayable) {
        func handling(of track: BridgePlan.Track) -> Stream.Handling {
            switch track.rendition.delivery {
            case .copy: .copied
            case .video: .converted(to: "hevc")
            case .audio: .converted(to: "flac")
            }
        }
        let video = Stream(
            kind: .video, codec: plan.video.rendition.stream.parameters.codecName, handling: handling(of: plan.video))
        let delivered = plan.audio.map { track in
            Stream(
                kind: .audio, codec: track.rendition.stream.parameters.codecName, handling: handling(of: track),
                audio: Stream.Audio(track.rendition.stream))
        }
        let leftOut = plan.omittedAudio.map { stream in
            Stream(
                kind: .audio, codec: stream.parameters.displayName, handling: .leftOut, audio: Stream.Audio(stream))
        }
        self.init(bridgedBecause: reason, streams: [video] + delivered + leftOut)
    }
}

extension DeliveryFacts.Stream.Audio {
    init(_ stream: DemuxedStream) {
        self.init(
            stream: stream.index, title: stream.title, language: stream.language, codec: stream.parameters.codecName,
            profile: stream.parameters.profileName,
            channels: stream.parameters.channelCount > 0 ? stream.parameters.channelCount : nil)
    }
}

/// What a bridged delivery has cost so far, from the requests AVPlayer has made of it.
public struct BridgeActivity: Sendable, Equatable {
    public let requests: Int
    /// Requests AVPlayer gave up on before their last byte.
    public let dropped: Int
    public let bytesServed: Int
    /// From the source, by every segment read and the opening.
    public let bytesRead: Int
    public let worstFirstByte: Duration?
    /// Seconds of media for each second of decoding and encoding, of the slowest converted
    /// segment and of the middle one. Nil when nothing was converted.
    public let slowestConversion: Double?
    public let medianConversion: Double?
    /// The least memory the process had left before the system's limit. Nil where the system
    /// reports no limit.
    public let lowestHeadroom: Int?

    public init(
        requests: Int, dropped: Int, bytesServed: Int, bytesRead: Int, worstFirstByte: Duration?,
        slowestConversion: Double?, medianConversion: Double?, lowestHeadroom: Int?
    ) {
        self.requests = requests
        self.dropped = dropped
        self.bytesServed = bytesServed
        self.bytesRead = bytesRead
        self.worstFirstByte = worstFirstByte
        self.slowestConversion = slowestConversion
        self.medianConversion = medianConversion
        self.lowestHeadroom = lowestHeadroom
    }

    init(_ report: BridgeReport) {
        self.init(
            requests: report.requests, dropped: report.dropped, bytesServed: report.bytesServed,
            bytesRead: report.bytesFetched, worstFirstByte: report.worstFirstByte,
            slowestConversion: report.slowestConversion, medianConversion: report.medianConversion,
            lowestHeadroom: report.memory.lowestHeadroom)
    }
}
