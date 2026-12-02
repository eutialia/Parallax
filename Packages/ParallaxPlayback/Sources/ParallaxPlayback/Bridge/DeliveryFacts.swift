import Foundation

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

        public let kind: Kind
        /// As the file names it: "h264", "dts DTS-HD MA".
        public let codec: String
        public let handling: Handling

        public init(kind: Kind, codec: String, handling: Handling) {
            self.kind = kind
            self.codec = codec
            self.handling = handling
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
        let delivered = ([(Stream.Kind.video, plan.video)] + plan.audio.map { (.audio, $0) }).map { kind, track in
            let handling: Stream.Handling = switch track.rendition.delivery {
            case .copy: .copied
            case .video: .converted(to: "hevc")
            case .audio: .converted(to: "flac")
            }
            return Stream(kind: kind, codec: track.rendition.stream.parameters.codecName, handling: handling)
        }
        let leftOut = plan.omittedAudio.map { Stream(kind: .audio, codec: $0, handling: .leftOut) }
        self.init(bridgedBecause: reason, streams: delivered + leftOut)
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
