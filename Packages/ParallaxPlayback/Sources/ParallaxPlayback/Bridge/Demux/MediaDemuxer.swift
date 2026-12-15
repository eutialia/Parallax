import AetherLibavcodec
import AetherLibavformat
import AetherLibavutil
import Dispatch
import Foundation
import ParallaxCore
import Synchronization

/// One elementary stream of a container.
struct DemuxedStream: Sendable {
    enum Kind: Sendable, Equatable { case video, audio, subtitle, other }

    let index: Int
    let kind: Kind
    let parameters: CodecParameters
    /// Nanoseconds in one unit of the container's clock for this stream. A stored time is
    /// exact only to this.
    let tick: Int64
    /// Frames per second as the container declares it, or as the spacing of its packets'
    /// times gives it where it declares none. Nil for audio, and when neither says.
    let frameRate: FrameRate?
    /// As the container spells it: "jpn", "en". Nil when it names none.
    let language: String?
    let title: String?
    /// The container marks the stream as the one to play when the viewer chose none.
    let isDefault: Bool
    let isForced: Bool
    let isHearingImpaired: Bool
    let packetTimes: PacketTimes

    struct FrameRate: Sendable, Equatable {
        let numerator: Int64
        let denominator: Int64
    }
}

/// What the times a stream's packets carry say of when each frame is shown or heard.
enum PacketTimes: Sendable, Equatable {
    /// Every packet carries the time its frame is shown or heard. The stream may be copied:
    /// a copied frame goes out at the time its packet carries.
    case presentation
    /// Every packet carries the time it is decoded, and the pictures are stored out of the
    /// order they show in. Only a decoder says when each picture shows.
    case decodeOnly
    /// Some packets carry no time, or another frame's.
    case incomplete
}

/// One compressed sample, byte for byte as the container stores it.
struct MediaPacket: Sendable, Equatable {
    let stream: Int
    /// Nanoseconds. Nil when the container gives the sample no time. The decode time, in a
    /// stream whose `packetTimes` are `decodeOnly`.
    let presentationTime: Int64?
    /// Nanoseconds. Nil when the container gives the sample no decode time, and in a container
    /// whose keyframes are known by their presentation time.
    let decodeTime: Int64?
    /// Nanoseconds. Nil when the container gives the sample no length, or one past an hour.
    let duration: Int64?
    let isKeyframe: Bool
    let data: Data
    /// Sample frames at the start of what the packet decodes to that the container marks as
    /// the codec's priming. Zero for video, and for every audio packet but a stream's first.
    let primingSamples: Int

    func shown(at time: Int64?) -> MediaPacket {
        MediaPacket(
            stream: stream, presentationTime: time, decodeTime: decodeTime, duration: duration,
            isKeyframe: isKeyframe, data: data, primingSamples: primingSamples)
    }
}

/// A video keyframe a read can start at.
struct IndexedKeyframe: Sendable, Equatable {
    /// Nanoseconds.
    let time: Int64
    /// Where in the file a read for this keyframe starts.
    let position: Int64
    /// Nanoseconds. Set in a container whose keyframes are known by it, and where the index
    /// finds a keyframe by it and it is no fixed time before `time`.
    let decodeTime: Int64?

    init(time: Int64, position: Int64, decodeTime: Int64? = nil) {
        self.time = time
        self.position = position
        self.decodeTime = decodeTime
    }
}

/// How a demuxer lists the keyframes of a file that has no index.
struct KeyframeListing: Sendable {
    /// A file this size or smaller is read whole, which lists every keyframe. A 138 MB
    /// recording took 2.2 s that way; samples 8 MB apart would have left it 17 keyframes.
    static let wholeReadSize: Int64 = 256 << 20
    /// Told of each packet the listing reads.
    let progress: ListingProgress?
    /// Whether the time for sampling is up. Sampling then goes on only where a segment would
    /// be larger than the largest one.
    let timeIsUp: @Sendable () -> Bool

    init(progress: ListingProgress? = nil, timeIsUp: @escaping @Sendable () -> Bool = { false }) {
        self.progress = progress
        self.timeIsUp = timeIsUp
    }
}

/// How far the read that lists a file's keyframes has come, so a deadline can tell a long read
/// from a stuck one.
final class ListingProgress: Sendable {
    private let packets = Atomic(0)

    var packetsRead: Int { packets.load(ordering: .relaxed) }

    func readPacket() {
        packets.add(1, ordering: .relaxed)
    }
}

/// Takes one read's packets, on the demuxer's queue, which it may block.
protocol PacketSink: AnyObject {
    /// Checked between packets: a read whose sink is cancelled stops with `CancellationError`.
    var isCancelled: Bool { get }
    /// Whether the read may stop at the end of its span. A sink that decodes says no until it
    /// has the span's last sample, which a decoder may give only when handed a later packet.
    var isSatisfied: Bool { get }
    func accept(_ packet: MediaPacket) throws
}

extension PacketSink {
    var isSatisfied: Bool { true }
}

/// A container opened through libavformat, read in spans between listed keyframes.
///
/// A read returns the same packets for the same span whatever was read before it, which is
/// what lets a segment be built from its index alone.
///
/// The actor runs on a queue of its own because libavformat blocks its thread on every read.
actor MediaDemuxer {
    enum OpenFailure: Error, Equatable {
        case outOfMemory
        /// libavformat does not recognize the bytes, or the headers are damaged.
        case unreadableContainer(code: Int32)
        /// A container the bridge has no rules for reading in spans. `name` is libavformat's:
        /// "ogg".
        case unbridgedContainer(name: String)
        case noVideoStream
    }

    /// libavformat stopped a read with a code of its own while the reader reported no error:
    /// damaged data in the middle of the file.
    struct ReadFailure: Error, Equatable {
        let code: Int32
    }

    nonisolated let streams: [DemuxedStream]
    /// The file's chapters, as libavformat lists them.
    nonisolated let chapters: [StoredChapter]
    nonisolated let videoStream: Int
    /// Nanoseconds. Nil when the container does not say.
    nonisolated let duration: Int64?
    nonisolated let fileSize: Int64

    private let queue: DispatchSerialQueue
    private nonisolated let container: BridgedContainer
    private let cache: SessionBlockCache
    private let source: DemuxerSource
    private var context: UnsafeMutablePointer<AVFormatContext>
    private let packet: UnsafeMutablePointer<AVPacket>
    /// Nanoseconds: the first timestamp of the file, as libavformat reports it.
    nonisolated let start: Int64
    nonisolated var isMatroska: Bool { container == .matroska }
    /// In the video's ticks: how long after the time the index gives a keyframe its picture
    /// shows. For video timed by picture order from its decode times, how long after the n-th
    /// packet is decoded the picture that shows n-th shows.
    private let showDelay: Int64
    /// The video's packets do not say when their own pictures show, and its pictures say what
    /// order they show in: each read works out the show times (`ShowTimesByPictureOrder`).
    private let timesVideoByPictureOrder: Bool
    /// The times the pictures show at are the ones the packets store as show times, in another
    /// order. Otherwise they are the times the packets are decoded at.
    private let showsVideoAtStoredShowTimes: Bool
    private let decodeOrderShowTimes: DecodeOrderShowTimes?
    private let listing: KeyframeListing
    private var listed: [IndexedKeyframe]? {
        didSet { listedPositions = Self.indexPositions(of: listed, in: container) }
    }
    /// Where the index's keyframes are stored. An MP4's sample table lists as keyframes
    /// pictures libavformat does not mark as it reads them: an I-picture that is no IDR and
    /// comes with no recovery point. The spans are cut by the index, so a read takes its word.
    private var listedPositions: Set<Int64> = []
    /// Where the lines of `textSubtitles` go as any read passes them.
    private let subtitleLines: EmbeddedSubtitleLines?
    private let textSubtitles: Set<Int>
    /// Where a stretch of video with no pictures goes as any read passes into it.
    private let emptyStretches: EmptyStretches?
    /// How many video packets the reads have left out.
    private(set) var picturesLeftOut = 0
    /// Where the last packet read from each stream ends, in the stream's ticks, since the last
    /// seek.
    private var packetEnds: [Int32: Int64] = [:]
    /// Where the last packet read from each audio stream ends by the time libavformat gave it,
    /// in the stream's ticks, since the last seek.
    private var timedAudioEnds: [Int32: Int64] = [:]

    /// What times the pictures of RealVideo 3 and 4 in a RealMedia file, since the last seek.
    private lazy var realVideoShowTimes = makeRealVideoShowTimes()

    private func makeRealVideoShowTimes() -> RealVideoShowTimes? {
        guard container.stampsBPicturesAfterThePacketBefore else { return nil }
        return switch context.pointee.streams[videoStream]?.pointee.codecpar.pointee.codec_id {
        case AV_CODEC_ID_RV30: RealVideoShowTimes(.three)
        case AV_CODEC_ID_RV40: RealVideoShowTimes(.four)
        default: nil
        }
    }

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// What this demuxer's reads have fetched from the reader, rather than found kept.
    var bytesFetched: Int { source.bytesFetched }

    /// A demuxer with blocks of its own.
    static func open(_ reader: any RandomAccessReading) async throws -> MediaDemuxer {
        try await open(SessionBlockCache(reader: reader, size: try await reader.fileSize), subtitleLines: nil)
    }

    /// A demuxer over blocks other demuxers of the file share. With `keyframes`, the list one
    /// of them made, it makes none of its own. With `skippingAttachments`, a Matroska file's
    /// attachments are passed over unread, its cover art among them. Every read hands the text
    /// subtitle lines it passes to `subtitleLines`. With `decodeOrderShowTimes`, the show
    /// times the file stores for its video follow the order it is decoded in, which only the
    /// file's own sample table shows.
    static func open(
        _ cache: SessionBlockCache, keyframes: [IndexedKeyframe]? = nil, listing: KeyframeListing = .init(),
        skippingAttachments: Bool = false, decodeOrderShowTimes: DecodeOrderShowTimes? = nil,
        subtitleLines: EmbeddedSubtitleLines?, emptyStretches: EmptyStretches? = nil
    ) async throws -> MediaDemuxer {
        let queue = DispatchSerialQueue(label: "parallax.media-demuxer", qos: .userInitiated)
        let opened = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    try Opened(
                        cache: cache, skippingAttachments: skippingAttachments,
                        decodeOrderShowTimes: decodeOrderShowTimes)
                })
            }
        }
        return MediaDemuxer(
            opened, cache: cache, keyframes: keyframes, listing: listing,
            decodeOrderShowTimes: decodeOrderShowTimes, subtitleLines: subtitleLines,
            emptyStretches: emptyStretches, queue: queue)
    }

    private init(
        _ opened: sending Opened, cache: SessionBlockCache, keyframes: [IndexedKeyframe]?, listing: KeyframeListing,
        decodeOrderShowTimes: DecodeOrderShowTimes?, subtitleLines: EmbeddedSubtitleLines?,
        emptyStretches: EmptyStretches?, queue: DispatchSerialQueue
    ) {
        self.queue = queue
        self.cache = cache
        container = opened.container
        source = opened.source
        context = opened.context
        packet = opened.packet
        streams = opened.streams
        chapters = opened.chapters
        videoStream = opened.videoStream
        duration = opened.duration
        fileSize = opened.fileSize
        start = opened.start
        showDelay = opened.showDelay
        timesVideoByPictureOrder = opened.timesVideoByPictureOrder
        showsVideoAtStoredShowTimes = opened.showsVideoAtStoredShowTimes
        self.decodeOrderShowTimes = decodeOrderShowTimes
        self.listing = listing
        listed = keyframes
        listedPositions = Self.indexPositions(of: keyframes, in: opened.container)
        self.subtitleLines = subtitleLines
        self.emptyStretches = emptyStretches
        textSubtitles = Set(opened.streams.compactMap { EmbeddedSubtitle($0)?.id })
    }

    isolated deinit {
        var packet: UnsafeMutablePointer<AVPacket>? = packet
        av_packet_free(&packet)
        let io = context.pointee.pb
        var context: UnsafeMutablePointer<AVFormatContext>? = context
        avformat_close_input(&context)
        DemuxerSource.free(io)
    }

    /// The time the file ends, in nanoseconds of its own time. `duration` is this demuxer's.
    nonisolated func end(of duration: Int64, lastSegmentStart: Int64, firstKeyframe: Int64) -> Int64 {
        container.end(
            of: duration, startingAt: start, lastSegmentStart: lastSegmentStart, firstKeyframe: firstKeyframe)
    }

    /// Samples of one file read together while its keyframes are listed. Eight is what a share's
    /// reader has on the wire at once.
    static let samplesAtOnce = 8

    /// The video keyframes a span can start at, in file order. A file with no index is read
    /// for them: whole, or in samples when it is large and a read may start at any packet.
    /// The first call makes the list.
    func keyframes() async throws -> [IndexedKeyframe] {
        if let listed { return listed }
        guard case .packet = container.spanStart, fileSize > KeyframeListing.wholeReadSize else {
            return try spanKeyframes()
        }
        let made = try await sampledKeyframes().listed()
        listed = made
        return made
    }

    /// The list a read cuts its span from. A sampled file has it from `keyframes()`, which its
    /// session calls before any read, so what is listed here is read whole or from the index.
    func spanKeyframes() throws -> [IndexedKeyframe] {
        if let listed { return listed }
        let made = switch container.spanStart {
        case .indexEntry: try indexedKeyframes()
        case .packet, .packetReadFromTheStart: try everyKeyframe().listed()
        }
        listed = made
        return made
    }

    private static func indexPositions(of keyframes: [IndexedKeyframe]?, in container: BridgedContainer) -> Set<Int64> {
        guard case .indexEntry = container.spanStart else { return [] }
        return Set(keyframes?.map(\.position) ?? [])
    }

    private func isKeyframe(_ packet: UnsafeMutablePointer<AVPacket>) -> Bool {
        packet.pointee.flags & AV_PKT_FLAG_KEY != 0
            || Int(packet.pointee.stream_index) == videoStream && listedPositions.contains(packet.pointee.pos)
    }

    /// The keyframes of the video stream's index as the container stores it. Matroska loads
    /// its Cues on the first seek.
    private func indexedKeyframes() throws -> [IndexedKeyframe] {
        try seek(toVideoTick: 0)
        // The seek reports success when the read of the Cues failed, and the index is then
        // short or empty.
        if let failure = source.takeFailure() { throw failure }
        let stream = context.pointee.streams[videoStream]
        let entries = (0..<avformat_index_get_entries_count(stream)).compactMap { index in
            avformat_index_get_entry(stream, index).flatMap { $0.pointee.flags & AVINDEX_KEYFRAME == 0 ? nil : $0.pointee }
        }
        // The sample table's keyframes are the index's, one for one.
        let offsets = (showsVideoAtStoredShowTimes ? decodeOrderShowTimes?.keyframeOffsets : nil)
            .flatMap { $0.count == entries.count ? $0 : nil }
        return entries.enumerated().map { place, entry in
            let delay = offsets.map { showDelay &+ $0[place] &- $0[0] } ?? showDelay
            return IndexedKeyframe(
                time: nanoseconds(entry.timestamp &+ delay, of: videoStream), position: entry.pos,
                decodeTime: offsets == nil ? nil : nanoseconds(entry.timestamp, of: videoStream))
        }
    }

    private func everyKeyframe() throws -> [IndexedKeyframe] {
        switch container.seek {
        case .byte: try seek(toByte: 0)
        // A byte seek to the start of an ASF read on from past its first keyframe. A program
        // stream's keyframes were listed from the same seek.
        case .time, .timeBeforeDecodeTime: try seek(toVideoTick: 0)
        }
        return try readingOn(ahead: Self.listingReadsAhead) {
            var found: [IndexedKeyframe] = []
            while let keyframe = try nextKeyframe(before: fileSize) { found.append(keyframe) }
            return found
        }
    }

    /// A sample is a seek and a short read far from every other, so the samples of a round
    /// are read together, each by a demuxer of its own over the blocks this one reads.
    private func sampledKeyframes() async throws -> [IndexedKeyframe] {
        let sampler = KeyframeSampler(fileSize: fileSize, limits: .standard)
        var samples: [KeyframeSampler.Sample] = []
        var demuxers = [self]
        while true {
            let ranges = sampler.nextRanges(after: samples, timeIsUp: listing.timeIsUp(), atMost: Self.samplesAtOnce)
            guard !ranges.isEmpty else { break }
            while demuxers.count < ranges.count {
                demuxers.append(try await MediaDemuxer.open(
                    cache, listing: listing, decodeOrderShowTimes: decodeOrderShowTimes,
                    subtitleLines: subtitleLines, emptyStretches: emptyStretches))
            }
            samples += try await withThrowingTaskGroup(of: KeyframeSampler.Sample.self) { group in
                for (demuxer, range) in zip(demuxers, ranges) {
                    group.addTask { try await demuxer.sample(range) }
                }
                return try await group.reduce(into: []) { $0.append($1) }
            }
        }
        return samples.compactMap(\.keyframe)
    }

    private func sample(_ range: Range<Int64>) throws -> KeyframeSampler.Sample {
        try seek(toByte: range.lowerBound)
        return KeyframeSampler.Sample(searched: range, keyframe: try nextKeyframe(before: range.upperBound))
    }

    /// The next video keyframe the read comes to, nil when a video packet at or past `limit`
    /// or the end of the file comes first. Only the video's packets come in the order they
    /// are stored. A keyframe with no time cannot bound a span, and one with no position is
    /// not where a read can start.
    private func nextKeyframe(before limit: Int64) throws -> IndexedKeyframe? {
        while let packet = try nextPacket() {
            defer { av_packet_unref(packet) }
            try Task.checkCancellation()
            listing.progress?.readPacket()
            guard Int(packet.pointee.stream_index) == videoStream, packet.pointee.pos >= 0 else { continue }
            if packet.pointee.pos >= limit { return nil }
            guard packet.pointee.flags & AV_PKT_FLAG_KEY != 0, let time = time(of: packet) else { continue }
            guard findsKeyframesByDecodeTime else { return IndexedKeyframe(time: time, position: packet.pointee.pos) }
            if let decodeTime = decodeTime(of: packet) {
                return IndexedKeyframe(time: time, position: packet.pointee.pos, decodeTime: decodeTime)
            }
        }
        return nil
    }

    /// The packets of `stream` in the span that starts at keyframe `lower` and ends before
    /// keyframe `upper`, in file order, handed to `sink` as they are read. `upper` equal to the
    /// keyframe count reads to the end of the file.
    ///
    /// Video belongs to the span by position: every packet from the lower keyframe up to the
    /// upper one, so pictures that display before their keyframe stay with it. A sink that is
    /// not satisfied at the upper keyframe is handed the packets after it until it is. Audio
    /// belongs by time: every packet timed in `[lower, upper)`. The first span also takes
    /// whatever is timed before its keyframe. Neighboring spans therefore share no packet and
    /// drop none.
    ///
    /// With `takingLaterAudio`, audio has no upper time: the span also takes the audio timed
    /// after it that the read comes by. That is for the span an audio track ends in.
    ///
    /// An audio frame is timed by where `clock` starts the MP4 sample it goes into, so frames
    /// the muxer joins stay in one span.
    ///
    /// With `warmUp`, audio is handed over from that many nanoseconds before the span, and on
    /// past its end until the sink is satisfied: what a sink that decodes needs.
    func read<Sink: PacketSink>(
        _ stream: Int, from lower: Int, to upper: Int, takingLaterAudio: Bool = false, clock: MediaClock? = nil,
        warmUp: Int64 = 0, into sink: Sink
    ) throws {
        let keyframes = try spanKeyframes()
        precondition(keyframes.indices.contains(lower) && lower < upper && upper <= keyframes.count)
        let lowerTime = lower == 0 ? Int64.min : keyframes[lower].time
        let upperTime = upper == keyframes.count ? Int64.max : keyframes[upper].time
        if stream == videoStream {
            // A video span needs nothing stored before its keyframe, and a listed keyframe is
            // where a read can start.
            try seek(to: keyframes[lower])
            try readingOn(ahead: 1) {
                try readVideo(
                    from: lower == 0 ? Int64.min : spanTime(of: keyframes[lower]),
                    to: upper == keyframes.count ? Int64.max : spanTime(of: keyframes[upper]), into: sink)
            }
            return
        }
        let audioUpperTime = takingLaterAudio ? Int64.max : upperTime
        let earliest = lower == 0 ? Int64.min : lowerTime - warmUp
        // The listed keyframe no read starts before: the span's own, or the last one the
        // warm-up starts at or after.
        let first = warmUp == 0 ? lower : keyframes[...lower].lastIndex { $0.time <= earliest } ?? 0
        if case .byAudioSeek = container.audioPlacement {
            // A sink that decodes is handed the block the span starts in from its start.
            let wholeBlocks = warmUp > 0
            if try seek(toIndexed: stream, atOrBefore: earliest) {
                _ = try readingOn(ahead: 1) {
                    try readAudio(
                        stream, from: earliest, to: audioUpperTime, videoEnd: upperTime, clock: clock,
                        startedEarlyEnough: true, wholeBlocks: wholeBlocks, into: sink)
                }
                return
            }
            // The index leaves the stream out. The read starts a listed keyframe early, and
            // twice as many each time it comes to no audio timed before the span.
            var back = 1
            while true {
                let from = first - back
                try seek(to: keyframes[max(from, 0)])
                let tookItAll = try readingOn(ahead: 1) {
                    try readAudio(
                        stream, from: earliest, to: audioUpperTime, videoEnd: upperTime, clock: clock,
                        startedEarlyEnough: from <= 0, wholeBlocks: wholeBlocks, into: sink)
                }
                if tookItAll { return }
                back *= 2
            }
        }
        guard case .before(let search) = container.audioPlacement else {
            // A seek that goes by time takes the warm-up itself. The listed keyframe before a
            // sampled one may be a segment away.
            if case .timeBeforeDecodeTime = container.seek {
                try seek(to: keyframes[lower], warmUp: warmUp)
            } else {
                try seek(to: keyframes[first])
            }
            _ = try readingOn(ahead: 1) {
                try readAudio(
                    stream, from: earliest, to: audioUpperTime, videoEnd: upperTime, clock: clock,
                    startedEarlyEnough: true, into: sink)
            }
            return
        }
        // Audio may be stored ahead of the keyframe it plays with, so the read starts earlier.
        // The last place it can start is the previous listed keyframe, which may be a long
        // span back.
        let floor = keyframes[..<first].last { $0.position < keyframes[first].position }?.position
            ?? keyframes[first].position
        // The search goes back from the span's own keyframe, and by the warm-up's share of the
        // bytes before it: the listed keyframe before may be a segment of 256 MB away.
        var back = lower == 0 ? 0
            : Self.audioLookback(search, before: keyframes[lower], after: keyframes[lower - 1])
                + Self.bytes(lasting: warmUp, before: keyframes[lower], after: keyframes[lower - 1])
        let nanoseconds = { self.nanoseconds($0, of: self.videoStream) }
        while true {
            let (start, looked) = try Self.audioReadPlace(
                lookingBack: back, before: keyframes[lower].position, floor: floor
            ) {
                try Self.audioReadStart(
                    search, from: $0, before: keyframes[lower], after: keyframes[max(first - 1, 0)],
                    nanoseconds: nanoseconds, bytes: bytes(at:length:))
            }
            back = looked
            try seek(toByte: start ?? floor)
            let tookItAll = try readingOn(ahead: 1) {
                try readAudio(
                    stream, from: earliest, to: audioUpperTime, videoEnd: upperTime, clock: clock,
                    startedEarlyEnough: start == nil, into: sink)
            }
            if tookItAll { return }
            back *= 2
        }
    }

    /// A listing reads the whole file and nothing drops it for another place, so 8 MB of it are
    /// on their way at a time. A span's read is dropped at a seek, and leaves 2 MB behind.
    private static let listingReadsAhead = 4

    /// Runs a read that takes every packet up to where it ends, so `ahead` reads' worth of what
    /// it comes to next are asked for before it reaches them.
    private func readingOn<T>(ahead: Int, _ read: () throws -> T) rethrows -> T {
        source.readsAhead = ahead
        defer { source.readsAhead = 0 }
        return try read()
    }

    /// `read`'s packets, collected.
    func packets(_ stream: Int, from lower: Int, to upper: Int) throws -> [MediaPacket] {
        let collected = CollectingSink()
        try read(stream, from: lower, to: upper, into: collected)
        return collected.packets
    }

    /// The first span's video and audio packets, each stream's in file order, up to the first of:
    /// `videoPackets` video packets whose show times are known, `audioPackets` of each stream in `audio` and `audioSpan` nanoseconds of
    /// each stream in `spanned`; `byteLimit` bytes from the first keyframe; keyframe `upper`.
    /// What a plan needs to describe the streams and place them in time, without reading a
    /// first span that may be hundreds of megabytes.
    func opening(
        before upper: Int, videoPackets: Int, audioPackets: Int, of audio: Set<Int>, audioSpan: Int64 = 0,
        of spanned: Set<Int> = [], byteLimit: Int
    ) throws -> [MediaPacket] {
        let keyframes = try spanKeyframes()
        let upperTime = upper == keyframes.count ? Int64.max : keyframes[upper].time
        try seek(to: keyframes[0])
        var collected: [MediaPacket] = []
        var counts: [Int: Int] = [:]
        var spans: [Int: (first: Int64, last: Int64)] = [:]
        var bytes = 0
        while let packet = try nextPacket() {
            defer { av_packet_unref(packet) }
            let stream = Int(packet.pointee.stream_index)
            let isKeyframe = isKeyframe(packet)
            if stream == videoStream, isKeyframe, let time = time(of: packet), time >= upperTime { break }
            let started = counts[videoStream] != nil || stream == videoStream && isKeyframe
            guard stream == videoStream ? started : streams[stream].kind == .audio,
                  let demuxed = demuxed(packet)
            else { continue }
            collected.append(demuxed)
            counts[stream, default: 0] += 1
            if let time = demuxed.presentationTime { spans[stream] = (spans[stream]?.first ?? time, time) }
            if started { bytes += demuxed.data.count }
            let enough = counts[videoStream, default: 0] >= videoPackets
                && audio.allSatisfy { counts[$0, default: 0] >= audioPackets }
                && spanned.allSatisfy { spans[$0].map { $0.last - $0.first >= audioSpan } == true }
            if enough || bytes > byteLimit { break }
        }
        return collected
    }

    /// The picture a stream marked as attached carries: an MP4's `covr`.
    func attachedPicture() -> Data? {
        (0..<Int(context.pointee.nb_streams)).lazy.compactMap { [context] index -> Data? in
            guard let stream = context.pointee.streams[index]?.pointee,
                  stream.disposition & AV_DISPOSITION_ATTACHED_PIC != 0, stream.attached_pic.size > 0
            else { return nil }
            return Data(bytes: stream.attached_pic.data, count: Int(stream.attached_pic.size))
        }.first
    }

    /// The video's packets from the keyframe a seek to `time`, in nanoseconds of the file's own
    /// time, lands on, handed to `sink` until it is satisfied. That keyframe is at or before
    /// `time` in a container with an index. In one without (TS, PS) the seek lands on a packet
    /// before `time` and the keyframe is the first read from there, at most one past `time`.
    /// A sink that is never satisfied is handed packets up to the first keyframe `VideoSpanRead.runOn`
    /// after the one the read starts at.
    func readVideo(fromKeyframeNear time: Int64, into sink: some PacketSink) throws {
        try seek(toVideoTick: av_rescale_q(time, Self.nanoseconds, timeBase(of: videoStream)))
        try readVideoFromNextKeyframe(into: sink)
    }

    /// The video's packets starting at `keyframe` (already indexed by `keyframes()`), handed to
    /// `sink` until it is satisfied or `VideoSpanRead.runOn` past the keyframe.
    ///
    /// A Matroska Cue (or a time-before-decode seek in MPG) can land at the start of a cluster
    /// that holds an earlier keyframe before `keyframe`; skipping keyframes before
    /// `spanTime(of: keyframe)` lands on the exact target keyframe.
    func readVideo(at keyframe: IndexedKeyframe, into sink: some PacketSink) throws {
        try seek(to: keyframe)
        let minimumTime = keyframe.time <= start ? Int64.min : spanTime(of: keyframe)
        try readVideoFromNextKeyframe(minimumTime: minimumTime, into: sink)
    }

    private func readVideoFromNextKeyframe(minimumTime: Int64 = .min, into sink: some PacketSink) throws {
        let showTimes = videoShowTimes()
        var started = false
        var startTime: Int64?
        var followsEmptyPicture = false
        while let packet = try nextPacket() {
            defer { av_packet_unref(packet) }
            if sink.isCancelled { throw CancellationError() }
            guard Int(packet.pointee.stream_index) == videoStream else { continue }
            if isKeyframe(packet) {
                let time = spanTime(of: packet)
                if started, let startTime, let time, time - startTime >= VideoSpanRead.runOn {
                    for timed in showTimes?.finish() ?? [] { try sink.accept(timed) }
                    return
                }
                if !started, time.map({ $0 >= minimumTime }) ?? (minimumTime == .min) {
                    (started, startTime) = (true, time)
                }
            }
            guard started, !leavesOut(packet, followsEmptyPicture: &followsEmptyPicture) else { continue }
            for timed in timed(packet, by: showTimes) {
                try sink.accept(timed)
                if sink.isSatisfied { return }
            }
        }
        for timed in showTimes?.finish() ?? [] { try sink.accept(timed) }
    }

    private func readVideo(from lowerTime: Int64, to upperTime: Int64, into sink: some PacketSink) throws {
        var span = VideoSpanRead(from: lowerTime, to: upperTime)
        let showTimes = videoShowTimes()
        var followsEmptyPicture = false
        while let packet = try nextPacket() {
            defer { av_packet_unref(packet) }
            if sink.isCancelled { throw CancellationError() }
            let isVideo = Int(packet.pointee.stream_index) == videoStream
            let isKeyframe = isVideo && isKeyframe(packet)
            switch span.next(
                isVideo: isVideo, keyframeTime: isKeyframe ? spanTime(of: packet) : nil, satisfied: sink.isSatisfied
            ) {
            case .stop:
                // A read that stops between keyframes has handed its sink all it asked for.
                if isKeyframe { for timed in showTimes?.finish() ?? [] { try sink.accept(timed) } }
                return
            case .skip: continue
            case .take:
                // The span above is cut by every keyframe read, an empty one too: a read
                // ends where its segment does, however far the stretch runs on.
                if leavesOut(packet, followsEmptyPicture: &followsEmptyPicture) { continue }
                for timed in timed(packet, by: showTimes) { try sink.accept(timed) }
            }
        }
        for timed in showTimes?.finish() ?? [] { try sink.accept(timed) }
    }

    /// What gives the video packets of one read their show times, for video timed by picture
    /// order. A read starts at a keyframe, where the numbering can be read from nothing before.
    private func videoShowTimes() -> PictureOrderShowTimes? {
        guard timesVideoByPictureOrder else { return nil }
        return PictureOrderShowTimes(streams[videoStream].parameters, spacing: pictureLength ?? 1)
    }

    /// A picture's length in nanoseconds, at the rate the pictures are spaced at where they
    /// are spaced evenly. The average is no such rate in a file whose times stall. Nil where
    /// the stream gives no rate.
    private var pictureLength: Int64? {
        guard let rate = context.pointee.streams[videoStream]?.pointee.r_frame_rate, rate.num > 0, rate.den > 0 else {
            return nil
        }
        return 1_000_000_000 * Int64(rate.den) / Int64(rate.num)
    }

    /// The video packets ready for a sink once `packet` is read: itself, when it carries its
    /// show time. Timed by picture order, the packets whose show times it settles.
    private func timed(_ packet: UnsafeMutablePointer<AVPacket>, by showTimes: PictureOrderShowTimes?) -> [MediaPacket] {
        guard let demuxed = demuxed(packet) else { return [] }
        return showTimes?.take(demuxed, read: packet) ?? [demuxed]
    }

    /// False, having handed nothing to `sink`, when the read started too late: the stream's
    /// first packet is timed at or after the span's start, so what is timed before it may be
    /// stored earlier.
    private func readAudio(
        _ stream: Int, from lowerTime: Int64, to upperTime: Int64, videoEnd: Int64, clock: MediaClock?,
        startedEarlyEnough: Bool, wholeBlocks: Bool = false, into sink: some PacketSink
    ) throws -> Bool {
        var belongs = false
        // With `wholeBlocks`, the packets since the last timed one, which is timed before the
        // span: the block the span starts in, when the next timed packet is past its start.
        var block: [MediaPacket] = []
        var seen = false
        var videoEnded = false
        var bytesPastVideo = 0
        while let packet = try nextPacket() {
            defer { av_packet_unref(packet) }
            if sink.isCancelled { throw CancellationError() }
            let from = Int(packet.pointee.stream_index)
            if from == videoStream, isKeyframe(packet), let time = time(of: packet), time >= videoEnd {
                videoEnded = true
            }
            if from == stream {
                // A frame with no time of its own follows the one before it in its lace.
                if let time = time(of: packet).map({ clock?.sampleStart(at: $0) ?? $0 }) {
                    if !seen, !startedEarlyEnough, time >= lowerTime { return false }
                    seen = true
                    if time >= upperTime, sink.isSatisfied { return true }
                    if !belongs, time > lowerTime { for held in block { try sink.accept(held) } }
                    block = []
                    belongs = time >= lowerTime
                }
                if let demuxed = demuxed(packet) {
                    if belongs { try sink.accept(demuxed) } else if wholeBlocks { block.append(demuxed) }
                }
            }
            if videoEnded {
                // An audio track that ends early never reaches the boundary. Without a limit
                // the read would run to the end of the file looking for it.
                bytesPastVideo += Int(packet.pointee.size)
                if bytesPastVideo > Self.audioSearchLimit { return true }
            }
        }
        // The file ends in the block the span starts in.
        if !belongs { for held in block { try sink.accept(held) } }
        return true
    }

    /// How far before `keyframe` an audio read first starts, or first looks for a place to.
    static func audioLookback(
        _ search: BridgedContainer.AudioSearch, before keyframe: IndexedKeyframe, after previous: IndexedKeyframe
    ) -> Int64 {
        switch search {
        case .matroskaClusters: audioLookback(before: keyframe, after: previous)
        case .bytesBefore(let bytes), .flashVideoTags(let bytes): bytes
        }
    }

    /// Where an audio read before the keyframe at `position` starts: the place `start` gives
    /// from `back` bytes before it, or from twice as far back while it gives none, as long as
    /// that is after `floor`; nil once the look reaches `floor`. With how far back it looked.
    static func audioReadPlace(
        lookingBack back: Int64, before position: Int64, floor: Int64, start: (Int64) throws -> Int64?
    ) rethrows -> (start: Int64?, back: Int64) {
        var back = back
        while true {
            let from = position - back
            guard from > floor else { return (nil, back) }
            if let found = try start(from) { return (found, back) }
            // A cluster may run 32 s: with none this close, one further back is still nearer
            // than the floor.
            back *= 2
        }
    }

    /// Where a read from `offset` or later can begin, `bytes` being the file's and `nanoseconds`
    /// turning a Matroska timestamp into nanoseconds. Nil when it can begin nowhere before
    /// `keyframe`.
    static func audioReadStart(
        _ search: BridgedContainer.AudioSearch, from offset: Int64, before keyframe: IndexedKeyframe,
        after previous: IndexedKeyframe, nanoseconds: (Int64) -> Int64, bytes: (Int64, Int) throws -> Data
    ) rethrows -> Int64? {
        switch search {
        case .matroskaClusters:
            try clusterStart(from: offset, before: keyframe, after: previous.time, nanoseconds: nanoseconds, bytes: bytes)
        case .bytesBefore: offset
        case .flashVideoTags: try tagStart(atOrBefore: offset, before: keyframe, bytes: bytes)
        }
    }

    /// The start of the last tag at or before `offset`, found by stepping back from
    /// `keyframe`'s: the four bytes before a tag are the size of the one before it. Nil when
    /// a size is not one a tag can have, as in a file written without them.
    private static func tagStart(
        atOrBefore offset: Int64, before keyframe: IndexedKeyframe, bytes: (Int64, Int) throws -> Data
    ) rethrows -> Int64? {
        // A file starts with nine bytes of header and a size of zero, and a tag with eleven.
        let firstTag: Int64 = 13
        var at = keyframe.position
        while at > offset, at > firstTag {
            let size = try bytes(at - 4, 4).reduce(Int64(0)) { $0 << 8 | Int64($1) }
            guard size >= 11, at - 4 - size >= firstTag else { return nil }
            at -= 4 + size
        }
        return at
    }

    /// The bytes `duration` nanoseconds take at the average rate of the index span before
    /// `keyframe`.
    static func bytes(lasting duration: Int64, before keyframe: IndexedKeyframe, after previous: IndexedKeyframe) -> Int64 {
        let bytes = Double(keyframe.position - previous.position)
        return Int64(bytes * Double(duration) / Double(max(keyframe.time - previous.time, 1)))
    }

    /// How far before `keyframe` an audio read first looks for a cluster: eight seconds of the
    /// index span before it, at that span's average rate. Audio is stored up to five seconds
    /// ahead (`interleaveLimit`). Never more than the span itself: two entries with one time
    /// would make the rate unbounded.
    static func audioLookback(before keyframe: IndexedKeyframe, after previous: IndexedKeyframe) -> Int64 {
        let bytes = Double(keyframe.position - previous.position)
        let seconds = Double(max(keyframe.time - previous.time, 1)) / 1e9
        return max(Int64(min(bytes / seconds * 8, bytes)), 1)
    }

    /// The first cluster at or after `offset` and before `keyframe`'s whose time lies between
    /// `previousTime` and the keyframe's. Nil when there is none. A byte seek resyncs on any
    /// four bytes that match a top-level ID, and media payload holds such bytes, so a read never
    /// starts at an offset this has not checked.
    private static func clusterStart(
        from offset: Int64, before keyframe: IndexedKeyframe, after previousTime: Int64,
        nanoseconds: (Int64) -> Int64, bytes: (Int64, Int) throws -> Data
    ) rethrows -> Int64? {
        let clusterID: [UInt8] = [0x1F, 0x43, 0xB6, 0x75]
        // Windows overlap by more than a cluster's ID, size, CRC-32 and Timestamp take, so a
        // cluster cut off at one window's end is read whole in the next.
        let overlap = 32
        var at = offset
        while at < keyframe.position {
            let window = try bytes(at, Int(min(Int64(1 << 16), keyframe.position - at + Int64(overlap))))
            guard window.count > overlap else { return nil }
            var index = window.startIndex
            while let found = window[index...].firstRange(of: clusterID) {
                let position = at + Int64(found.lowerBound - window.startIndex)
                if position >= keyframe.position { return nil }
                if let time = clusterTime(in: window[found.upperBound...]).map(nanoseconds),
                   time >= previousTime, time <= keyframe.time {
                    return position
                }
                index = found.lowerBound + 1
            }
            at += Int64(window.count - overlap)
        }
        return nil
    }

    /// The Timestamp a cluster starts with, read from the bytes after its ID: a size, then the
    /// Timestamp element (`E7`), which mkvmerge writes first and ffmpeg writes after a CRC-32
    /// (`BF`). In the stream's ticks.
    private static func clusterTime(in bytes: Data.SubSequence) -> Int64? {
        // An EBML size is as many bytes long as its first byte has leading zeros, plus one.
        guard let first = bytes.first, first != 0, case let sizeLength = first.leadingZeroBitCount + 1,
              bytes.count > sizeLength + 8 else { return nil }
        let child = bytes.index(bytes.startIndex, offsetBy: sizeLength)
        let crc: [UInt8] = [0xBF, 0x84]
        let element = bytes[child...].starts(with: crc) ? bytes.index(child, offsetBy: 6) : child
        guard bytes[element] == 0xE7 else { return nil }
        let size = bytes[bytes.index(after: element)]
        guard size & 0x80 != 0 else { return nil }
        let length = Int(size & 0x7F)
        let value = bytes.index(element, offsetBy: 2)
        guard (1...8).contains(length), bytes.distance(from: value, to: bytes.endIndex) >= length else { return nil }
        return bytes[value..<bytes.index(value, offsetBy: length)].reduce(0) { $0 << 8 | Int64($1) }
    }

    /// Which of the audio streams `clocks` names have a whole MP4 sample that starts at or after
    /// keyframe `index` and is stored at or after it: what `read` gives the span that starts
    /// there. A stream that runs on shows one within a moment of the keyframe, so the read is
    /// short when all of them do. It gives up on the rest once the video is `interleaveLimit`
    /// past the keyframe.
    func streams(_ clocks: [Int: MediaClock], continuingPastKeyframe index: Int) throws -> Set<Int> {
        let keyframe = try spanKeyframes()[index]
        try seek(to: keyframe)
        var frames: [Int: Int64] = [:]
        var continuing: Set<Int> = []
        while continuing.count < clocks.count, let packet = try nextPacket() {
            defer { av_packet_unref(packet) }
            guard let time = time(of: packet) else { continue }
            let from = Int(packet.pointee.stream_index)
            if let clock = clocks[from], clock.sampleStart(at: time) >= keyframe.time {
                frames[from, default: 0] += 1
                if frames[from, default: 0] >= clock.grid?.framesPerSample ?? 1 { continuing.insert(from) }
            }
            if from == videoStream, time >= keyframe.time + Self.interleaveLimit { break }
        }
        return continuing
    }

    /// The next packet of a stream the demuxer described at open, or nil at the end of the
    /// file. The caller unrefs it.
    ///
    /// libavformat adds a stream to a program stream when its first packet turns up. One that
    /// shows up past what it read at open, as a DVD's subtitles do, is in no plan.
    private func nextPacket() throws -> UnsafeMutablePointer<AVPacket>? {
        while true {
            var status = av_read_frame(context, packet)
            // The transport stream reader answers this where it finds no packet in the 64 KB
            // after a damaged one. The next call reads on from there.
            while status == DemuxerSource.Code.tryAgain, !source.hasFailed {
                status = av_read_frame(context, packet)
            }
            if status == DemuxerSource.Code.endOfFile, !source.hasFailed { return nil }
            try check(status)
            guard streams.indices.contains(Int(packet.pointee.stream_index)) else {
                av_packet_unref(packet)
                continue
            }
            timeFromThePacketBefore(packet)
            timeFromTheFrameBefore(packet)
            timeFromThePictureHeader(packet)
            if let subtitleLines, textSubtitles.contains(Int(packet.pointee.stream_index)), let line = demuxed(packet) {
                subtitleLines.take(line)
            }
            return packet
        }
    }

    /// Whether a video packet a read would take is left out of it: one whose bytes are all
    /// zero, where the file was never filled in, and each one stored after it up to the next
    /// keyframe, which is built on pictures that are missing. `followsEmptyPicture` is the
    /// read's own, false at its first keyframe.
    ///
    /// AVPlayer stops for good at an empty picture and no seek lands after it. With them left
    /// out it holds the picture before the stretch until the stretch has played.
    private func leavesOut(_ packet: UnsafeMutablePointer<AVPacket>, followsEmptyPicture: inout Bool) -> Bool {
        let isEmpty = packet.pointee.size > 0 && packet.pointee.data.map {
            UnsafeBufferPointer(start: $0, count: Int(packet.pointee.size)).allSatisfy { $0 == 0 }
        } ?? false
        if isEmpty, !followsEmptyPicture { reportEmptyStretch(from: packet) }
        followsEmptyPicture = isEmpty || followsEmptyPicture && !isKeyframe(packet)
        if followsEmptyPicture { picturesLeftOut += 1 }
        return followsEmptyPicture
    }

    /// The stretch runs into the second picture from the first keyframe listed after `packet`
    /// that has bytes where it is stored, a picture and a half past that keyframe. Each
    /// keyframe looked at is a block read, so a stretch another read has reported is not
    /// looked through again.
    ///
    /// The keyframe's own picture is no place to resume: once AVPlayer has buffered past a
    /// stretch, a seek that lands on the first picture after it shows that picture and one
    /// more, then none until the next keyframe, ten seconds on in the files measured. A seek
    /// that lands on any later picture shows them all (macOS 27, three stretches of two real
    /// files; no generated file does it).
    private func reportEmptyStretch(from packet: UnsafeMutablePointer<AVPacket>) {
        guard let emptyStretches, let listed, let start = time(of: packet), !emptyStretches.holds(start) else { return }
        var end: Int64?
        for keyframe in listed where keyframe.time > start {
            guard let stored = try? bytes(at: keyframe.position, length: Self.emptyProbeLength) else { return }
            if stored.contains(where: { $0 != 0 }) {
                end = keyframe.time + (pictureLength ?? 0) * 3 / 2
                break
            }
        }
        emptyStretches.take(from: start, to: end)
    }

    /// libavformat gives no time to the second H.264 packet it reads after a seek in an ASF
    /// (each of 4 seeks in a synthetic file; a read with no seek before it timed all 288). In
    /// a container that stores decode times, that packet starts where the one before it ends.
    private func timeFromThePacketBefore(_ packet: UnsafeMutablePointer<AVPacket>) {
        guard !container.storesPresentationTimes else { return }
        let stream = packet.pointee.stream_index
        if packet.pointee.pts == Self.noTime, packet.pointee.dts == Self.noTime, let end = packetEnds[stream] {
            packet.pointee.dts = end
        }
        packetEnds[stream] = packet.pointee.dts == Self.noTime || packet.pointee.duration <= 0
            ? nil : packet.pointee.dts + packet.pointee.duration
    }

    /// In a container that times split audio frames late, a frame timed a whole frame after the
    /// one before it ends starts where that one ends. A frame after a hole exactly its own
    /// length is moved into the hole, which then follows it.
    private func timeFromTheFrameBefore(_ packet: UnsafeMutablePointer<AVPacket>) {
        let stream = packet.pointee.stream_index
        guard container.timesSplitAudioFramesLate, streams[Int(stream)].kind == .audio else { return }
        let timed = packet.pointee.pts
        let length = packet.pointee.duration
        if let end = timedAudioEnds[stream], timed == end + length {
            packet.pointee.pts = end
        }
        timedAudioEnds[stream] = timed == Self.noTime || length <= 0 ? nil : timed + length
    }

    private func timeFromThePictureHeader(_ packet: UnsafeMutablePointer<AVPacket>) {
        guard Int(packet.pointee.stream_index) == videoStream, realVideoShowTimes != nil, let data = packet.pointee.data else {
            return
        }
        let stamped = packet.pointee.pts == Self.noTime ? nil : packet.pointee.pts
        let shown = realVideoShowTimes?.showTime(
            of: UnsafeBufferPointer(start: data, count: Int(packet.pointee.size)), stamped: stamped)
        packet.pointee.pts = shown ?? Self.noTime
    }

    /// For video timed by picture order, a time some picture shows at: the one that shows in
    /// this packet's turn, or the one stored with it. A keyframe's is its own, what it is listed
    /// at and a span is cut at.
    private func time(of packet: UnsafeMutablePointer<AVPacket>) -> Int64? {
        let stream = Int(packet.pointee.stream_index)
        if stream == videoStream, timesVideoByPictureOrder, !showsVideoAtStoredShowTimes {
            return packet.pointee.dts == Self.noTime ? nil : nanoseconds(packet.pointee.dts + showDelay, of: stream)
        }
        // libavformat gives a presentation time to some pictures of a stream it has only
        // decode times for, the B-pictures of MPEG-4 in an AVI. Such a stream is placed by its
        // decode times throughout.
        if packet.pointee.pts != Self.noTime, streams[stream].packetTimes != .decodeOnly {
            return nanoseconds(packet.pointee.pts, of: stream)
        }
        guard !container.storesPresentationTimes, packet.pointee.dts != Self.noTime else { return nil }
        return nanoseconds(packet.pointee.dts, of: stream)
    }

    private var findsKeyframesByDecodeTime: Bool { container.findsKeyframesByDecodeTime }

    /// The time a video span is bounded by: a keyframe's as listed, and a packet's as read.
    private func spanTime(of keyframe: IndexedKeyframe) -> Int64 {
        findsKeyframesByDecodeTime ? keyframe.decodeTime ?? keyframe.time : keyframe.time
    }

    private func spanTime(of packet: UnsafeMutablePointer<AVPacket>) -> Int64? {
        findsKeyframesByDecodeTime ? decodeTime(of: packet) : time(of: packet)
    }

    private func decodeTime(of packet: UnsafeMutablePointer<AVPacket>) -> Int64? {
        packet.pointee.dts == Self.noTime ? nil : nanoseconds(packet.pointee.dts, of: Int(packet.pointee.stream_index))
    }

    /// Nil for a packet that carries no bytes.
    private func demuxed(_ packet: UnsafeMutablePointer<AVPacket>) -> MediaPacket? {
        let stream = Int(packet.pointee.stream_index)
        let length = packet.pointee.duration > 0 ? nanoseconds(packet.pointee.duration, of: stream) : 0
        return packet.pointee.data.map { bytes in
            MediaPacket(
                stream: stream, presentationTime: time(of: packet),
                decodeTime: findsKeyframesByDecodeTime ? decodeTime(of: packet) : nil,
                duration: length > 0 && (stream != videoStream || length <= Self.longestPicture) ? length : nil,
                isKeyframe: isKeyframe(packet),
                data: Data(bytes: bytes, count: Int(packet.pointee.size)), primingSamples: primingSamples(of: packet))
        }
    }

    /// The codec delay a Matroska file or an MP4's edit list gives the stream, on the packet
    /// timed that long before the stream starts. libavformat marks it only on the first packet
    /// it reads, which a read after a seek is not, and a decoder that is not told drops its own
    /// guess at the priming: for WMA a frame more than the encoder put there.
    private func primingSamples(of packet: UnsafeMutablePointer<AVPacket>) -> Int {
        let stream = context.pointee.streams[Int(packet.pointee.stream_index)]!.pointee
        let parameters = stream.codecpar.pointee
        guard parameters.initial_padding > 0, parameters.sample_rate > 0, packet.pointee.pts != Self.noTime,
              stream.start_time != Self.noTime
        else { return 0 }
        let padding = av_rescale_q(
            Int64(parameters.initial_padding), AVRational(num: 1, den: parameters.sample_rate), stream.time_base)
        return abs(packet.pointee.pts + padding - stream.start_time) <= 1 ? Int(parameters.initial_padding) : 0
    }

    private func seek(to keyframe: IndexedKeyframe, warmUp: Int64 = 0) throws {
        // A reader opened again is at the file's first packet. The first span starts there,
        // with the audio stored ahead of its keyframe.
        if container.keepsItsPlaceAcrossASeek, keyframe == listed?.first {
            forgetWhatTheLastReadCameTo()
            return try reopen()
        }
        switch container.seek {
        case .byte: try seek(toByte: keyframe.position)
        case .time:
            try seek(toVideoTick: av_rescale_q(
                keyframe.decodeTime ?? keyframe.time, Self.nanoseconds, timeBase(of: videoStream)))
        case .timeBeforeDecodeTime(let lead):
            // The first span takes what is stored before its keyframe, from the seek the
            // keyframes were listed from.
            let time = keyframe == listed?.first ? 0 : spanTime(of: keyframe) - warmUp - lead
            try seek(toVideoTick: av_rescale_q(time, Self.nanoseconds, timeBase(of: videoStream)))
        }
    }

    /// Puts a read at the last place the file's index lists for `stream` at or before `time`,
    /// or at the first it lists. False, with the read put nowhere, for a stream the index
    /// leaves out.
    private func seek(toIndexed stream: Int, atOrBefore time: Int64) throws -> Bool {
        forgetWhatTheLastReadCameTo()
        // A reader opened again holds the file's own index alone: none of the places an
        // earlier read came by.
        try reopen()
        let stored = context.pointee.streams[stream]
        let tick = time == .min ? Int64.min : av_rescale_q(time, Self.nanoseconds, timeBase(of: stream))
        let place = max(av_index_search_timestamp(stored, tick, AVSEEK_FLAG_BACKWARD), 0)
        guard let entry = avformat_index_get_entry(stored, place)?.pointee.timestamp else { return false }
        try check(av_seek_frame(context, Int32(stream), entry, AVSEEK_FLAG_BACKWARD))
        return true
    }

    /// Opens the file again, so the next read starts from a reader that has read nothing. The
    /// header and the index are in the blocks the first open left.
    private func reopen() throws {
        let io = context.pointee.pb
        guard let allocated = avformat_alloc_context() else { throw OpenFailure.outOfMemory }
        allocated.pointee.pb = io
        // On failure avformat_open_input frees the context it was given.
        var opened: UnsafeMutablePointer<AVFormatContext>? = allocated
        _ = avio_seek(io, 0, SEEK_SET)
        try check(avformat_open_input(&opened, nil, context.pointee.iformat, nil))
        guard let opened else { throw OpenFailure.outOfMemory }
        var closed: UnsafeMutablePointer<AVFormatContext>? = context
        avformat_close_input(&closed)
        context = opened
    }

    private func seek(toVideoTick tick: Int64) throws {
        try seek(toTick: tick, of: videoStream)
    }

    private func seek(toTick tick: Int64, of stream: Int) throws {
        forgetWhatTheLastReadCameTo()
        if container.keepsItsPlaceAcrossASeek { try reopen() }
        try check(av_seek_frame(context, Int32(stream), tick, AVSEEK_FLAG_BACKWARD))
    }

    private func forgetWhatTheLastReadCameTo() {
        packetEnds = [:]
        timedAudioEnds = [:]
        realVideoShowTimes = makeRealVideoShowTimes()
    }

    /// Reading on from a byte seek in Matroska relies on FFmpegBuild's matroska-byte-seek-done
    /// patch. A seek by time in Matroska would make libavformat drop what precedes the keyframe
    /// it lands on.
    private func seek(toByte position: Int64) throws {
        forgetWhatTheLastReadCameTo()
        try check(av_seek_frame(context, -1, position, AVSEEK_FLAG_BYTE))
    }

    private func bytes(at offset: Int64, length: Int) throws -> Data {
        try source.bytes(at: offset, length: length).get()
    }

    /// Nanoseconds: an hour. A longer picture is a damaged sample table's, which can give one
    /// 2^32 ticks, and a count of ticks made from it overflows. A subtitle line can last longer.
    private static let longestPicture: Int64 = 3_600_000_000_000
    private static let audioSearchLimit = 4 << 20
    /// Enough of a keyframe to tell one stored from one never written.
    private static let emptyProbeLength = 16
    /// Nanoseconds. Muxers store a stream's packets within a cluster of the video they play
    /// with, and a cluster holds five seconds at most.
    private static let interleaveLimit: Int64 = 5_000_000_000
    private static let nanoseconds = AVRational(num: 1, den: 1_000_000_000)
    /// `AV_NOPTS_VALUE`, which does not import into Swift.
    fileprivate static let noTime = Int64.min

    private func nanoseconds(_ value: Int64, of stream: Int) -> Int64 {
        av_rescale_q(value, timeBase(of: stream), Self.nanoseconds)
    }

    private func timeBase(of stream: Int) -> AVRational {
        context.pointee.streams[stream]?.pointee.time_base ?? Self.nanoseconds
    }

    private func check(_ status: Int32) throws {
        guard status < 0 else { return }
        throw source.takeFailure() ?? ReadFailure(code: status)
    }
}

private final class CollectingSink: PacketSink {
    private(set) var packets: [MediaPacket] = []
    var isCancelled: Bool { false }
    func accept(_ packet: MediaPacket) { packets.append(packet) }
}

/// What opening a container produces, built on the demuxer's queue before the actor exists.
private struct Opened {
    let container: BridgedContainer
    let source: DemuxerSource
    let context: UnsafeMutablePointer<AVFormatContext>
    let packet: UnsafeMutablePointer<AVPacket>
    let streams: [DemuxedStream]
    let chapters: [StoredChapter]
    let videoStream: Int
    let duration: Int64?
    let start: Int64
    let fileSize: Int64
    let showDelay: Int64
    let timesVideoByPictureOrder: Bool
    let showsVideoAtStoredShowTimes: Bool

    init(cache: SessionBlockCache, skippingAttachments: Bool, decodeOrderShowTimes: DecodeOrderShowTimes?) throws {
        let source = DemuxerSource(cache: cache)
        guard let io = source.makeContext() else { throw MediaDemuxer.OpenFailure.outOfMemory }
        guard let packet = av_packet_alloc() else {
            DemuxerSource.free(io)
            throw MediaDemuxer.OpenFailure.outOfMemory
        }
        guard let allocated = avformat_alloc_context() else {
            var packet: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&packet)
            DemuxerSource.free(io)
            throw MediaDemuxer.OpenFailure.outOfMemory
        }
        allocated.pointee.pb = io

        // On failure avformat_open_input frees the context it was given, but not our I/O.
        var context: UnsafeMutablePointer<AVFormatContext>? = allocated
        var options: OpaquePointer?
        defer { av_dict_free(&options) }
        // Matroska's reader otherwise reads every attachment whole at open: the fonts of a
        // subtitled release, tens of megabytes.
        if skippingAttachments { av_dict_set(&options, "skip_attachments", "1", 0) }
        var status = avformat_open_input(&context, nil, nil, &options)
        let format = context?.pointee.iformat.map { String(cString: $0.pointee.name) } ?? ""
        let bridged = BridgedContainer(formatName: format)
        if status >= 0 {
            if let bridged { context?.pointee.probesize = bridged.analysisLimit }
            status = avformat_find_stream_info(context, nil)
        }
        let video = status >= 0 ? av_find_best_stream(context, AVMEDIA_TYPE_VIDEO, -1, -1, nil, 0) : -1
        let storedVideo = status >= 0 && video >= 0 ? context?.pointee.streams[Int(video)] : nil
        let describedVideo = storedVideo.flatMap { CodecParameters(copying: $0.pointee.codecpar) }
        // A program stream is among them though it stores show times: a keyframe read after a
        // seek may carry none.
        let byPictureOrder = if let bridged, let describedVideo, describedVideo.numbersPicturesInShowOrder {
            (bridged.findsKeyframesByDecodeTime
                || (!bridged.storesPresentationTimes || decodeOrderShowTimes != nil) && describedVideo.reorderDepth > 0)
                && PictureOrderCounts(describedVideo) != nil
        } else {
            false
        }
        // What a file says of its reorder depth can be less than its pictures do: a real MP4
        // joined from two encodes said one frame, in its header and beside its first
        // keyframes, over pictures stored two ahead further in. Their order is told from the
        // pictures, so the depth is the deepest either codec allows.
        if byPictureOrder { storedVideo?.pointee.codecpar.pointee.video_delay = Int32(CodecParameters.deepestReorder) }
        let videoParameters = byPictureOrder ? storedVideo.flatMap { CodecParameters(copying: $0.pointee.codecpar) } : describedVideo
        let showDelay: Int64 = if let bridged, let context, let videoParameters, byPictureOrder,
                                  bridged.findsKeyframesByDecodeTime {
            Self.showDelay(of: video, numberedBy: videoParameters, in: context, into: packet)
        } else if status >= 0, video >= 0, let bridged, bridged.indexesKeyframesByDecodeTime, let context {
            Self.firstShowDelay(of: video, in: context, into: packet)
        } else {
            0
        }

        // libavformat takes a failed read while it describes the streams for the end of the
        // file and reports success.
        let failure = source.takeFailure()
        guard let context, failure == nil, status >= 0, let bridged, video >= 0 else {
            var packet: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&packet)
            avformat_close_input(&context)
            DemuxerSource.free(io)
            if let failure { throw failure }
            if status < 0 { throw MediaDemuxer.OpenFailure.unreadableContainer(code: status) }
            if bridged == nil { throw MediaDemuxer.OpenFailure.unbridgedContainer(name: format) }
            throw MediaDemuxer.OpenFailure.noVideoStream
        }

        container = bridged
        self.source = source
        self.context = context
        self.packet = packet
        videoStream = Int(video)
        fileSize = cache.size
        self.showDelay = showDelay
        timesVideoByPictureOrder = byPictureOrder
        showsVideoAtStoredShowTimes = byPictureOrder && bridged.storesPresentationTimes && !bridged.findsKeyframesByDecodeTime
        // `AV_TIME_BASE` units, which are microseconds. A duration libavformat worked out from
        // the bitrate is a guess, and a file's end cannot be placed by one.
        duration = context.pointee.duration > 0 && context.pointee.duration_estimation_method != AVFMT_DURATION_FROM_BITRATE
            ? context.pointee.duration * 1000 : nil
        start = context.pointee.start_time == MediaDemuxer.noTime ? 0 : context.pointee.start_time * 1000
        let nanoseconds = AVRational(num: 1, den: 1_000_000_000)
        // A transport stream may carry several programs, and only the video's own streams play
        // with it. A file with no programs has none to tell apart.
        let program = av_find_program_from_stream(context, nil, video)?.pointee.id
        func playsWithTheVideo(_ index: Int) -> Bool {
            program == nil || av_find_program_from_stream(context, nil, Int32(index))?.pointee.id == program
        }
        let described = (0..<Int(context.pointee.nb_streams)).map { index -> DemuxedStream? in
            guard let stream = context.pointee.streams[index]?.pointee,
                  let parameters = CodecParameters(copying: stream.codecpar)
            else { return nil }
            let kind: DemuxedStream.Kind = switch stream.codecpar.pointee.codec_type {
            case _ where !playsWithTheVideo(index): .other
            case AVMEDIA_TYPE_VIDEO: .video
            case AVMEDIA_TYPE_AUDIO: .audio
            case AVMEDIA_TYPE_SUBTITLE: .subtitle
            default: .other
            }
            let rate = bridged.declaresFrameRate ? stream.avg_frame_rate : stream.r_frame_rate
            func tag(_ key: String) -> String? {
                av_dict_get(stream.metadata, key, nil, 0).map { String(cString: $0.pointee.value) }
                    .flatMap { $0.isEmpty ? nil : $0 }
            }
            return DemuxedStream(
                index: index, kind: kind, parameters: parameters,
                tick: av_rescale_q(1, stream.time_base, nanoseconds),
                frameRate: kind == .video && rate.num > 0 && rate.den > 0
                    ? .init(numerator: Int64(rate.num), denominator: Int64(rate.den)) : nil,
                language: tag("language").flatMap { $0 == "und" ? nil : $0 }, title: tag("title"),
                isDefault: stream.disposition & AV_DISPOSITION_DEFAULT != 0,
                isForced: stream.disposition & AV_DISPOSITION_FORCED != 0,
                isHearingImpaired: stream.disposition & AV_DISPOSITION_HEARING_IMPAIRED != 0,
                packetTimes: index == Int(video) && byPictureOrder ? .presentation
                    : !bridged.storesPresentationTimes && parameters.reorderDepth > 0 ? .decodeOnly
                    // A keyframe read after a seek may carry no presentation time.
                    : kind == .video && bridged.findsKeyframesByDecodeTime ? .incomplete : .presentation)
        }
        streams = described.compactMap(\.self)
        chapters = (0..<Int(context.pointee.nb_chapters)).compactMap { index in
            guard let chapter = context.pointee.chapters?[index]?.pointee else { return nil }
            let title = av_dict_get(chapter.metadata, "title", nil, 0).map { String(cString: $0.pointee.value) }
            return StoredChapter(start: av_rescale_q(chapter.start, chapter.time_base, nanoseconds), name: title)
        }
        guard streams.count == described.count else {
            var packet: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&packet)
            var context: UnsafeMutablePointer<AVFormatContext>? = context
            avformat_close_input(&context)
            DemuxerSource.free(io)
            throw MediaDemuxer.OpenFailure.outOfMemory
        }
    }

    /// In the video's ticks: how long after it is decoded the video's first picture shows,
    /// from its first packet, read before any seek.
    private static func firstShowDelay(
        of video: Int32, in context: UnsafeMutablePointer<AVFormatContext>, into packet: UnsafeMutablePointer<AVPacket>
    ) -> Int64 {
        while av_read_frame(context, packet) >= 0 {
            defer { av_packet_unref(packet) }
            guard packet.pointee.stream_index == video else { continue }
            let (shows, decodes) = (packet.pointee.pts, packet.pointee.dts)
            guard shows != MediaDemuxer.noTime, decodes != MediaDemuxer.noTime else { return 0 }
            let (delay, overflow) = shows.subtractingReportingOverflow(decodes)
            return overflow ? 0 : delay
        }
        return 0
    }

    /// In the video's ticks: how long after the n-th packet is decoded the picture that shows
    /// n-th shows, from the first picture of the file's first group that carries its show time,
    /// read before any seek. Zero when none does.
    private static func showDelay(
        of video: Int32, numberedBy parameters: CodecParameters, in context: UnsafeMutablePointer<AVFormatContext>,
        into packet: UnsafeMutablePointer<AVPacket>
    ) -> Int64 {
        guard let counts = PictureOrderCounts(parameters) else { return 0 }
        var showTimes = ShowTimesByPictureOrder<Int64>(reorderDepth: parameters.reorderDepth, spacing: 1)
        func delay(of shown: [ShowTimesByPictureOrder<Int64>.Shown]) -> Int64? {
            shown.lazy.compactMap { stored, turn in
                turn.flatMap { stored == MediaDemuxer.noTime ? nil : stored.subtractingReportingOverflow($0) }
                    .flatMap { $0.overflow ? nil : $0.partialValue }
            }.first
        }
        var started = false
        while av_read_frame(context, packet) >= 0 {
            defer { av_packet_unref(packet) }
            guard packet.pointee.stream_index == video else { continue }
            let isKeyframe = packet.pointee.flags & AV_PKT_FLAG_KEY != 0
            if started, isKeyframe { break }
            started = started || isKeyframe
            guard started else { continue }
            let (count, startsOver) = counts.count(of: packet)
            let shown = showTimes.take(
                packet.pointee.pts, count: count, isKeyframe: startsOver,
                time: packet.pointee.dts == MediaDemuxer.noTime ? nil : packet.pointee.dts)
            if let delay = delay(of: shown) { return delay }
        }
        return delay(of: showTimes.finish()) ?? 0
    }
}

/// Gives the video packets of one read their show times by picture order.
private final class PictureOrderShowTimes {
    private let counts: PictureOrderCounts
    private var showTimes: ShowTimesByPictureOrder<MediaPacket>

    /// Nil when the build has no parser for the codec.
    init?(_ parameters: CodecParameters, spacing: Int64) {
        guard let counts = PictureOrderCounts(parameters) else { return nil }
        self.counts = counts
        showTimes = ShowTimesByPictureOrder(reorderDepth: parameters.reorderDepth, spacing: spacing)
    }

    /// `demuxed` is `packet`, timed at its turn.
    func take(_ demuxed: MediaPacket, read packet: UnsafePointer<AVPacket>) -> [MediaPacket] {
        let (count, isKeyframe) = counts.count(of: packet)
        return showTimes.take(demuxed, count: count, isKeyframe: isKeyframe, time: demuxed.presentationTime)
            .map { $0.picture.shown(at: $0.showTime) }
    }

    func finish() -> [MediaPacket] {
        showTimes.finish().map { $0.picture.shown(at: $0.showTime) }
    }
}
