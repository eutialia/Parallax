import AetherLibavcodec
import AetherLibavutil
import Foundation

/// Decodes one video stream's packets through libavcodec, in software. A stream stored as
/// fields comes out as a whole picture for each field.
///
/// Lives on one thread: the demuxer's queue that reads the segment.
final class VideoDecoder {
    enum Failure: Error, Equatable {
        case outOfMemory
        case noDecoder
        case decoder(code: Int32)
        case deinterlacer(code: Int32)
    }

    private let context: UnsafeMutablePointer<AVCodecContext>
    private let packet: UnsafeMutablePointer<AVPacket>
    private let frame: UnsafeMutablePointer<AVFrame>
    private let transferredFrame: UnsafeMutablePointer<AVFrame>?
    private let isInterlaced: Bool
    private let timedByDecodeOrder: Bool
    /// The decode times of the packets handed over so far, for `timedByDecodeOrder`.
    private var decodeTimes: [Int64] = []
    private var deinterlacer: Deinterlacer?

    /// Whether this build of libavcodec has a software decoder for the stream.
    static func decodes(_ parameters: CodecParameters) -> Bool {
        codec(for: parameters) != nil
    }

    /// Whether VideoToolbox hardware decoding is worth trying for a single still decode.
    /// Uses a positive profile allowlist matching what Apple VideoToolbox decodes in silicon
    /// (excluding interlaced streams, 10-bit / 4:2:2 / 4:4:4 H.264, and HEVC RExt profiles).
    private static func eligibleForVideoToolbox(_ parameters: CodecParameters) -> Bool {
        guard !parameters.isInterlaced else { return false }
        let id = parameters.pointer.pointee.codec_id
        let profile = parameters.pointer.pointee.profile
        switch id {
        case AV_CODEC_ID_HEVC:
            return profile == AV_PROFILE_UNKNOWN
                || profile == AV_PROFILE_HEVC_MAIN
                || profile == AV_PROFILE_HEVC_MAIN_10
        case AV_CODEC_ID_H264:
            return profile == AV_PROFILE_UNKNOWN
                || profile == AV_PROFILE_H264_BASELINE
                || profile == AV_PROFILE_H264_CONSTRAINED_BASELINE
                || profile == AV_PROFILE_H264_MAIN
                || profile == AV_PROFILE_H264_HIGH
        default:
            return false
        }
    }

    /// libavcodec's own AV1 decoder only drives a hardware one, so AV1 goes to dav1d.
    private static func codec(for parameters: CodecParameters) -> UnsafePointer<AVCodec>? {
        let id = parameters.pointer.pointee.codec_id
        return id == AV_CODEC_ID_AV1 ? avcodec_find_decoder_by_name("libdav1d") : avcodec_find_decoder(id)
    }

    /// With `timedByDecodeOrder`, the packets' times are decode times and no packet says when
    /// its picture shows. Such a stream is MPEG-1, MPEG-2, MPEG-4, VC-1 or WMV3, whose
    /// B-pictures no picture is predicted from, so its decoder holds back one picture and gives
    /// each picture as it is handed the packet stored after the last one shown before it, so
    /// a picture shows at the decode time of the packet before the one that brought it out.
    ///
    /// With `preferHardware`, attaches a VideoToolbox hardware device context when the stream
    /// is eligible so 4K H.264 and HEVC keyframes decode in silicon instead of CPU.
    init(_ parameters: CodecParameters, timedByDecodeOrder: Bool, preferHardware: Bool = false) throws(Failure) {
        guard let codec = Self.codec(for: parameters) else { throw .noDecoder }
        var context = avcodec_alloc_context3(codec)
        guard let allocated = context else { throw .outOfMemory }
        var packet = av_packet_alloc(), frame = av_frame_alloc()
        guard let packet, let frame else {
            av_packet_free(&packet)
            av_frame_free(&frame)
            avcodec_free_context(&context)
            throw .outOfMemory
        }
        var status = avcodec_parameters_to_context(allocated, parameters.pointer)
        // Packets are handed over timed in nanoseconds.
        allocated.pointee.pkt_timebase = AVRational(num: 1, den: 1_000_000_000)
        // As many threads as the device has cores.
        allocated.pointee.thread_count = 0
        var transferred: UnsafeMutablePointer<AVFrame>?
        if status >= 0, preferHardware, Self.eligibleForVideoToolbox(parameters) {
            var hwDevice: UnsafeMutablePointer<AVBufferRef>?
            if av_hwdevice_ctx_create(&hwDevice, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, nil, nil, 0) >= 0,
               let hwDevice {
                allocated.pointee.hw_device_ctx = hwDevice
                transferred = av_frame_alloc()
            }
        }
        if status >= 0 { status = avcodec_open2(allocated, codec, nil) }
        guard status >= 0 else {
            var packet: UnsafeMutablePointer<AVPacket>? = packet, frame: UnsafeMutablePointer<AVFrame>? = frame
            av_packet_free(&packet)
            av_frame_free(&frame)
            av_frame_free(&transferred)
            avcodec_free_context(&context)
            throw .decoder(code: status)
        }
        self.context = allocated
        self.packet = packet
        self.frame = frame
        self.transferredFrame = transferred
        isInterlaced = parameters.isInterlaced
        self.timedByDecodeOrder = timedByDecodeOrder
    }

    deinit {
        var packet: UnsafeMutablePointer<AVPacket>? = packet, frame: UnsafeMutablePointer<AVFrame>? = frame
        var transferred = transferredFrame
        av_packet_free(&packet)
        av_frame_free(&frame)
        av_frame_free(&transferred)
        var context: UnsafeMutablePointer<AVCodecContext>? = context
        avcodec_free_context(&context)
    }

    /// The pictures the decoder gives for `source`, in the order they are shown, each timed
    /// in nanoseconds in `pts`. A stream of fields gives each frame's two pictures one frame
    /// late, the second timed halfway to the next frame. It may give none, or ones earlier packets held. A
    /// picture is `take`'s only for the call. A packet the decoder refuses is passed over: a
    /// damaged picture, or one that needs pictures from before the read started.
    func decode(_ source: MediaPacket, into take: (UnsafePointer<AVFrame>) throws -> Void) throws {
        guard av_new_packet(packet, Int32(source.data.count)) >= 0 else { throw Failure.outOfMemory }
        defer { av_packet_unref(packet) }
        source.data.copyBytes(to: packet.pointee.data, count: source.data.count)
        if timedByDecodeOrder {
            packet.pointee.pts = Self.noTime
            packet.pointee.dts = source.presentationTime ?? Self.noTime
            if let time = source.presentationTime { decodeTimes.append(time) }
        } else {
            packet.pointee.pts = source.presentationTime ?? Self.noTime
            // The decoder times a picture whose packet has no presentation time from this.
            packet.pointee.dts = source.decodeTime ?? Self.noTime
        }
        if source.isKeyframe { packet.pointee.flags |= AV_PKT_FLAG_KEY }
        guard avcodec_send_packet(context, packet) >= 0 else { return }
        try receive(into: take)
    }

    /// The pictures the decoder still holds, when the stream has no more packets.
    func finish(into take: (UnsafePointer<AVFrame>) throws -> Void) throws {
        if avcodec_send_packet(context, nil) >= 0 { try receive(into: take) }
        try deinterlacer?.finish(into: take)
    }

    private func receive(into take: (UnsafePointer<AVFrame>) throws -> Void) throws {
        while avcodec_receive_frame(context, frame) >= 0 {
            defer { av_frame_unref(frame) }
            if timedByDecodeOrder {
                // The last pictures come out with no packet behind them.
                let broughtOutBy = frame.pointee.pkt_dts
                frame.pointee.pts = (broughtOutBy == Self.noTime
                    ? decodeTimes.last : decodeTimes.last { $0 < broughtOutBy }) ?? Self.noTime
            } else if frame.pointee.pts == Self.noTime {
                frame.pointee.pts = frame.pointee.best_effort_timestamp
            }
            guard isInterlaced else {
                if frame.pointee.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue, let transferredFrame {
                    defer { av_frame_unref(transferredFrame) }
                    guard av_hwframe_transfer_data(transferredFrame, frame, 0) >= 0,
                          av_frame_copy_props(transferredFrame, frame) >= 0
                    else { continue }
                    try take(transferredFrame)
                } else {
                    try take(frame)
                }
                continue
            }
            if let deinterlacer, deinterlacer.takes(frame) {
                try deinterlacer.push(frame, into: take)
            } else {
                // The stream changed size: the filter still holds the last frame of the old one.
                try deinterlacer?.finish(into: take)
                let made = try Deinterlacer(for: frame)
                deinterlacer = made
                try made.push(frame, into: take)
            }
        }
    }

    /// `AV_NOPTS_VALUE`, which does not import into Swift.
    static let noTime = Int64.min
}
