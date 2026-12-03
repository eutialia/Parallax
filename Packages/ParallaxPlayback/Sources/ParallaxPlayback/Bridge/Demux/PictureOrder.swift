import AetherLibavcodec

/// What the probe read of an MP4 whose video's show times follow the order it is decoded in.
struct DecodeOrderShowTimes: Sendable, Equatable {
    /// In the video's ticks: how long after its decode time each keyframe is stored to show,
    /// in the order the index lists them. Empty where the file gives none.
    let keyframeOffsets: [Int64]
}

/// Works out when each picture of a video stream shows, for a stream whose packets carry the
/// right times in the wrong places: the times the pictures are decoded at, or the times they
/// show at, given out in the order they are stored.
///
/// H.264 and HEVC number their pictures in the order they show, and a stream is decoded at the
/// rate it is shown. So the picture that shows n-th shows at the n-th earliest of the packets'
/// times. A picture's place in that order is known once `reorderDepth` pictures stored after it
/// wait with it: the stream promises that no more than that many are stored ahead of a picture
/// they show after.
///
/// A damaged file repeats a time and leaves out the one after it. A picture that would show
/// less than half of `spacing` after the one before shows `spacing` after it instead.
struct ShowTimesByPictureOrder<Picture> {
    typealias Shown = (picture: Picture, showTime: Int64?)

    private let reorderDepth: Int
    private let spacing: Int64
    /// The pictures not handed back yet, in the order they were taken.
    private var held: [Shown] = []
    /// How many pictures were handed back: the place of `held`'s first among all taken.
    private var handedBack = 0
    /// The pictures whose place in the show order is not known yet, by their place among all
    /// taken.
    private var waiting: [(count: Int, taken: Int)] = []
    /// The times of the packets taken that no picture shows at yet. A packet with no time
    /// takes its `turn` from the packet before it.
    private var freeTimes: [(time: Int64?, turn: Int64)] = []
    private var lastTurn = Int64.min
    private var lastShown: Int64?
    /// The highest count since the numbering last started over.
    private var highestCount: Int?

    init(reorderDepth: Int, spacing: Int64) {
        self.reorderDepth = reorderDepth
        self.spacing = max(spacing, 1)
    }

    /// Takes the next picture stored, with its picture order `count` and the `time` its packet
    /// carries. `isKeyframe` is true for a picture a decoder can start at. The pictures whose
    /// show times are now known come back in the order they were taken.
    mutating func take(_ picture: Picture, count: Int, isKeyframe: Bool, time: Int64?) -> [Shown] {
        // The numbering starts over at a keyframe no picture read before it is predicted
        // across, and every picture before that one shows before it. A keyframe the numbering
        // runs on through counts higher than all before it.
        if isKeyframe, let highestCount, count <= highestCount {
            showWaiting(downTo: 0)
            self.highestCount = nil
        }
        waiting.append((count, handedBack + held.count))
        held.append((picture, nil))
        lastTurn = time ?? lastTurn
        freeTimes.append((time, lastTurn))
        highestCount = max(highestCount ?? count, count)
        showWaiting(downTo: reorderDepth)
        return handBack()
    }

    /// Every picture still held, for a read that ends where every picture read shows before
    /// any picture stored after: at a keyframe, or at the end of the file.
    mutating func finish() -> [Shown] {
        showWaiting(downTo: 0)
        highestCount = nil
        return handBack()
    }

    /// Gives the earliest free times to the waiting pictures with the lowest counts, until
    /// `kept` of them wait.
    private mutating func showWaiting(downTo kept: Int) {
        while waiting.count > kept {
            let next = waiting.indices.min { (waiting[$0].count, waiting[$0].taken) < (waiting[$1].count, waiting[$1].taken) }!
            let earliest = freeTimes.indices.min { freeTimes[$0].turn < freeTimes[$1].turn }!
            let time = freeTimes.remove(at: earliest).time.map { time in
                lastShown.map { time <= $0 + (spacing - 1) / 2 ? $0 + spacing : time } ?? time
            }
            lastShown = time ?? lastShown
            held[waiting.remove(at: next).taken - handedBack].showTime = time
        }
    }

    /// A picture is handed back once every picture taken before it is.
    private mutating func handBack() -> [Shown] {
        let waitingFirst = waiting.map(\.taken).min().map { $0 - handedBack } ?? held.count
        let shown = Array(held[..<waitingFirst])
        held.removeFirst(waitingFirst)
        handedBack += waitingFirst
        return shown
    }
}

/// Reads the picture order count of each packet of an H.264 or HEVC stream, with libavcodec's
/// parser. It reads slice headers only and decodes nothing.
final class PictureOrderCounts {
    private let parser: UnsafeMutablePointer<AVCodecParserContext>
    private var context: UnsafeMutablePointer<AVCodecContext>?

    /// Nil when the build has no parser for the codec.
    init?(_ parameters: CodecParameters) {
        guard let parser = av_parser_init(Int32(parameters.pointer.pointee.codec_id.rawValue)) else { return nil }
        var context = avcodec_alloc_context3(nil)
        // An MP4 keeps the parameter sets outside the packets, in the codec parameters.
        guard let allocated = context, avcodec_parameters_to_context(allocated, parameters.pointer) >= 0 else {
            avcodec_free_context(&context)
            av_parser_close(parser)
            return nil
        }
        parser.pointee.flags |= PARSER_FLAG_COMPLETE_FRAMES
        self.parser = parser
        self.context = allocated
    }

    deinit {
        av_parser_close(parser)
        avcodec_free_context(&context)
    }

    /// The count of the picture `packet` holds, and whether a decoder can start at it. The
    /// packets of a read are handed over in the order they are stored, from a keyframe on: a
    /// count is told from the one before it.
    func count(of packet: UnsafePointer<AVPacket>) -> (count: Int, isKeyframe: Bool) {
        var parsed: UnsafeMutablePointer<UInt8>?
        var parsedSize: Int32 = 0
        _ = av_parser_parse2(
            parser, context, &parsed, &parsedSize, packet.pointee.data, packet.pointee.size,
            packet.pointee.pts, packet.pointee.dts, packet.pointee.pos)
        return (Int(parser.pointee.output_picture_number), parser.pointee.key_frame == 1)
    }
}
