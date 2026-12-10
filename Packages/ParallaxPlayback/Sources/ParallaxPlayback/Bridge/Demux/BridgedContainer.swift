/// The container libavformat read a file as. It holds what differs between libavformat's
/// readers and cannot be seen in the file. What a file's index holds and what its streams are
/// coded in are read from the file, never from this.
enum BridgedContainer {
    case matroska
    /// MPEG-TS, and M2TS with its four bytes ahead of each packet.
    case transportStream
    case flashVideo
    case avi
    case asf
    /// An MPEG program stream: MPG, and a DVD's VOB.
    case programStream
    /// MP4 and QuickTime.
    case mp4
    /// RM and RMVB.
    case realMedia

    /// `formatName` is libavformat's own: "matroska,webm", "mpegts". Nil for a reader whose span
    /// reads are not proven, as Ogg's.
    init?(formatName: String) {
        if formatName.contains("matroska") {
            self = .matroska
        } else if formatName == "mpegts" {
            self = .transportStream
        } else if formatName == "flv" {
            self = .flashVideo
        } else if formatName == "avi" {
            self = .avi
        } else if formatName == "asf" {
            self = .asf
        } else if formatName == "mpeg" {
            self = .programStream
        } else if formatName.hasPrefix("mov") {
            self = .mp4
        } else if formatName == "rm" {
            self = .realMedia
        } else {
            return nil
        }
    }

    /// Where a read may start.
    enum SpanStart {
        /// Only where the file's own index points. A file with no index has no span.
        case indexEntry
        /// At any packet: a read from any byte finds the next one. The file has no index, so
        /// its keyframes are listed by reading it, whole or in samples.
        case packet
        /// Only at a packet a read from the file's start came to. The file has no index, so
        /// its keyframes are listed by reading all of it.
        case packetReadFromTheStart
    }

    var spanStart: SpanStart {
        switch self {
        // A byte seek resyncs at the next cluster, and a packet's position is not one.
        // AVI: `idx1` lists every frame. MP4: the sample table lists every sample, and spans
        // cut at each of a synthetic file's 24 keyframes, read out of order, gave the packets a
        // read of the whole file did.
        case .matroska, .avi, .mp4: .indexEntry
        // The file ends with an index of each stream, the video's listing its keyframes. Spans
        // cut at each of a real file's 39, read out of order, gave the 4,256 pictures a read
        // of the whole file did. A file ffmpeg wrote, or one cut short, has no index and no
        // span.
        case .realMedia: .indexEntry
        // A byte seek to each keyframe's position gave the packets a read of the whole file
        // did, from that keyframe on, in every stream: 72 keyframes of four synthetic files.
        // libavformat's index of one is the packets its last seek by time read through, which
        // are not keyframes.
        case .transportStream: .packet
        // A byte seek to each keyframe's tag gave the packets a read of the whole file did (48
        // keyframes of two synthetic files). A tag has nothing to resync on, and the keyframe
        // list a file's metadata may hold is written by tools that get it wrong.
        case .flashVideo: .packetReadFromTheStart
        // The index libavformat held after a seek was empty (two synthetic files).
        case .asf: .packetReadFromTheStart
        // Its index lists every packet as a keyframe. A read from each of 60 bytes spread
        // over each of two real files came to a keyframe a read of the whole file listed, at
        // the same times.
        case .programStream: .packet
        }
    }

    /// How a read is put at a listed keyframe.
    enum Seek {
        /// To the keyframe's position.
        case byte
        /// To the keyframe's time, through the file's index.
        case time
        /// To this many nanoseconds before the keyframe's decode time. The read skips forward
        /// to the keyframe.
        case timeBeforeDecodeTime(Int64)
    }

    var seek: Seek {
        switch self {
        case .matroska, .transportStream, .flashVideo: .byte
        // The reader counts frames to time them and a byte seek leaves the count where it was:
        // none of 48 keyframes of two synthetic files came back at its own time. A seek by
        // time gave every one, and put the audio at its own packet for that time. libavformat's
        // MP4 reader takes no byte seek.
        case .avi, .mp4: .time
        // The reader keeps its place inside a data packet across a byte seek. A seek by time
        // lands on the keyframe or one keyframe early, and a read skips to the keyframe: the
        // spans of 25 keyframes of four synthetic files and 221 of three real ones gave the
        // packets a read of the whole file did, the real ones read by a demuxer that had not
        // listed the keyframes itself.
        case .asf: .time
        // A seek to a listed keyframe's time goes through the file's index and reads nothing
        // on its way. A byte seek goes where the reader was in the middle of a packet
        // (`keepsItsPlaceAcrossASeek`): 26 of a real file's 39 spans then failed.
        case .realMedia: .time
        // A byte seek to a keyframe's position gave other packets than a read of the whole
        // file did (4 of 5 keyframes of a synthetic file). A seek by time goes by decode
        // time, and one to the keyframe's own landed past its first bytes: 336 of the 350
        // tried in two real files were not read. From 0.1 s, 0.7 s, 1 s and 2 s before it,
        // each of the files' 1,201 was, and spans cut at sampled keyframes gave every video
        // and audio packet of a read of the whole file. A program stream times a packet every 0.7 s at least.
        case .programStream: .timeBeforeDecodeTime(700_000_000)
        }
    }

    /// Whether a packet carries the time its picture is shown. Where it carries only the time
    /// it is decoded, that is the time it is shown for a stream that stores its pictures in
    /// the order they show.
    var storesPresentationTimes: Bool {
        switch self {
        case .matroska, .transportStream, .flashVideo, .programStream, .mp4, .realMedia: true
        case .avi, .asf: false
        }
    }

    /// True where the file's index gives a keyframe the time it is decoded, though its packet
    /// carries the time it shows.
    var indexesKeyframesByDecodeTime: Bool {
        switch self {
        case .matroska, .transportStream, .flashVideo, .avi, .asf, .programStream, .realMedia: false
        // Each of a synthetic file's 24 keyframes was listed 83 ms, two pictures, before the
        // time its packet carried.
        case .mp4: true
        }
    }

    /// False where the rate libavformat reports is its average over the packets it read to
    /// describe the file.
    var declaresFrameRate: Bool {
        switch self {
        case .matroska, .transportStream, .flashVideo, .avi, .programStream, .mp4, .realMedia: true
        // That average was 293/12 for H.264 at 24 pictures a second in a synthetic file. The
        // rate libavformat fits to the spacing of the packets' times was 24.
        case .asf: false
        }
    }

    /// True where a read after a seek may give a keyframe no presentation time, so a span's
    /// keyframe is known by its decode time.
    var findsKeyframesByDecodeTime: Bool {
        switch self {
        case .matroska, .transportStream, .flashVideo, .avi, .asf, .mp4, .realMedia: false
        // Where a seek lands decides it: 17 of 1,330 keyframes of four files came back with
        // no presentation time after a seek to the keyframe before, 1 of 1,201 of two real
        // files after one to 1 s before its decode time, none of those after one to 0.7 s
        // before. Each had the decode time a read of the whole file gave it.
        case .programStream: true
        }
    }

    /// True where libavformat gives an audio frame that starts in one packet and ends in the
    /// next the next one's time, a frame late. The frame after it carries the same time, which
    /// is its own.
    var timesSplitAudioFramesLate: Bool {
        switch self {
        case .matroska, .transportStream, .flashVideo, .avi, .asf, .mp4, .realMedia: false
        // 95 of 9,374 AC-3 frames of a real file, and 9 of 1,876 of a synthetic one.
        case .programStream: true
        }
    }

    /// True where a B-picture's packet is stamped just after the packet before it, and the time
    /// the picture shows is in its own header (`RealVideoShowTimes`).
    var stampsBPicturesAfterThePacketBefore: Bool {
        switch self {
        case .matroska, .transportStream, .flashVideo, .avi, .asf, .programStream, .mp4: false
        // 3,188 of a real file's 4,256 RealVideo 3 pictures. Timed from their headers, each
        // has the time ffmpeg, which has the parser, gives it.
        case .realMedia: true
        }
    }

    /// True where libavformat's reader carries what it was in the middle of across a seek, so a
    /// read after one starts from a reader opened again.
    var keepsItsPlaceAcrossASeek: Bool {
        switch self {
        case .matroska, .transportStream, .flashVideo, .avi, .asf, .programStream, .mp4: false
        // The reader keeps how much is left of a packet that holds several pictures, and how
        // far into a block of audio it is, and a seek to a listed place clears neither. In a
        // real file, and in a synthetic one with three pictures to a packet, the read after a
        // read that ended inside a packet failed as damaged data. From a reader opened again,
        // 39 spans of the real file, read out of order, gave each of its 4,256 pictures and
        // 6,160 audio frames.
        case .realMedia: true
        }
    }

    /// How a read for a span's audio is placed.
    enum AudioPlacement {
        /// By the seek to the keyframe, which puts the audio at its own packet for that time.
        case bySeek
        /// Audio may be stored ahead of the keyframe it plays with, so a read starts before it.
        case before(AudioSearch)
        /// By a seek of its own, to the last place the file's index lists for the audio at or
        /// before the span's start. Where the index leaves the audio out, from a listed
        /// keyframe before the span's, as far back as it takes to come to audio timed before
        /// the span.
        case byAudioSeek
    }

    /// Where before a keyframe a read can start.
    enum AudioSearch {
        /// At the cluster starts, the only places a read can begin.
        case matroskaClusters
        /// This many bytes before the keyframe, then twice that, and on.
        case bytesBefore(Int64)
        /// At the tag starts. Each is found from the tag after it, which is preceded by its
        /// size. The first look is this many bytes back, then twice that, and on.
        case flashVideoTags(Int64)
    }

    var audioPlacement: AudioPlacement {
        switch self {
        case .matroska: .before(.matroskaClusters)
        // A multiplexer sends video ahead of the audio it plays with, so a read from the
        // keyframe itself starts early enough: of 72 keyframes in four synthetic files none
        // had its audio stored before it. This is the first step back for a file that does.
        case .transportStream: .before(.bytesBefore(Self.wholePackets))
        // Tags are stored in the order they decode, as a transport stream's packets are.
        case .flashVideo: .before(.flashVideoTags(Self.wholePackets))
        case .avi, .asf, .programStream, .mp4: .bySeek
        // RealAudio is stored in blocks, a block's frames scrambled across its packets and
        // only its first packet timed: 80 frames, 1.86 s, in a real file whose keyframes are
        // as little as 67 ms apart. The file's index of the audio lists where each block
        // starts. The audio rendition of that file, its 17 segments fetched out of order, was
        // ffmpeg's decode of the file to within 70 parts in 32,768 at every sample.
        case .realMedia: .byAudioSeek
        }
    }

    /// 72 KB, a whole number of packets of 188 bytes and of a disc's 192, so a read that starts
    /// this far before a packet starts at one.
    private static let wholePackets: Int64 = 188 * 192 * 2

    /// The bytes libavformat may read to describe the streams.
    var analysisLimit: Int64 {
        switch self {
        // Most of libavformat's 5 MB is spent waiting for a subtitle stream to show a packet.
        // One megabyte gave the same codec, profile, reorder depth and frame rate on 74 real
        // files.
        case .matroska: 1_000_000
        // A recording starts part way through a keyframe interval, and the parameter sets come
        // with the next keyframe: at a disc's 40 Mbit/s one megabyte is a fifth of a second.
        // This is libavformat's own limit.
        case .transportStream: 5_000_000
        // libavformat's own limit.
        case .flashVideo, .avi, .asf, .programStream, .mp4, .realMedia: 5_000_000
        }
    }

    /// The time the file ends, in nanoseconds of its own time, from the duration libavformat
    /// reports for it and the time it says the file starts.
    func end(of duration: Int64, startingAt start: Int64, lastSegmentStart: Int64, firstKeyframe: Int64) -> Int64 {
        switch self {
        case .matroska:
            // Muxers disagree on Duration. ffmpeg writes the time the last sample ends; mkvmerge
            // writes the length, which is the same thing only for a file that starts at zero. A
            // value at or before the last segment's start can only be a length.
            duration > lastSegmentStart ? duration : firstKeyframe + duration
        case .flashVideo:
            // The file's metadata gives the time its last tag ends, counted from zero. A
            // capture that starts part way through a stream gives a length.
            duration > lastSegmentStart ? duration : firstKeyframe + duration
        case .transportStream, .avi, .asf, .programStream, .mp4, .realMedia:
            // libavformat measures from the first timestamp of the file to the last.
            start + duration
        }
    }
}
