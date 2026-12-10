import Foundation

/// When the pictures of RealVideo 3 and 4 show, from the pictures' own headers.
///
/// A RealMedia file stamps the packet of a picture that others are built on with the time it
/// shows. It stamps a B-picture's packet one millisecond after the packet before it. The first
/// slice of every picture holds the low 13 bits of the millisecond it shows at, so a B-picture
/// shows that many milliseconds before the last picture that carried its own time. This is the
/// rule of libavcodec's parser for the two codecs, which libavformat leaves the times to and
/// FFmpegBuild does not build. One real file, of RealVideo 3, has been timed by it.
struct RealVideoShowTimes {
    enum Version {
        case three
        case four
    }

    private let version: Version
    /// The last picture others are built on: the time its packet was stamped, and the 13 bits
    /// its header holds. Nil until a read comes to one.
    private var anchor: (stamped: Int64, header: Int64)?

    init(_ version: Version) {
        self.version = version
    }

    private static let headerBits: Int64 = 0x1FFF

    /// The millisecond the picture in `packet` shows at. `packet` is as libavformat hands it
    /// over: a count of slices less one, eight bytes for each slice, then the slices. Nil for a
    /// packet too short to hold a header, and for a B-picture read before any picture it could
    /// be timed from.
    mutating func showTime(of packet: some Collection<UInt8>, stamped: Int64?) -> Int64? {
        guard let first = packet.first else { return stamped }
        let header = packet.dropFirst(9 + Int(first) * 8).prefix(4)
        guard header.count == 4 else { return stamped }
        let word = header.reduce(Int64(0)) { $0 << 8 | Int64($1) }
        let (kind, time) = switch version {
        case .three: (word >> 27 & 3, word >> 7 & Self.headerBits)
        case .four: (word >> 29 & 3, word >> 6 & Self.headerBits)
        }
        let isBPicture = kind == 3
        if !isBPicture, let stamped {
            anchor = (stamped, time)
            return stamped
        }
        guard let anchor else { return nil }
        return isBPicture
            ? anchor.stamped - ((anchor.header - time) & Self.headerBits)
            : anchor.stamped + ((time - anchor.header) & Self.headerBits)
    }
}
