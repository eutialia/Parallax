import ParallaxCoreTestSupport
import Testing
@testable import ParallaxPlayback

/// `ShowTimesByPictureOrder` over generated streams, held to the rule stated on the whole
/// stream at once: sort the pictures into the order they show, and the n-th shows at the n-th
/// packet's time, or a spacing after the one before where that time comes less than half a
/// spacing after it.
@Suite("ShowTimesByPictureOrder — properties")
struct ShowTimesByPictureOrderProperties {
    private struct Picture: CustomStringConvertible {
        /// Where the picture shows among all of the stream's.
        let shown: Int
        let count: Int
        let isKeyframe: Bool
        let time: Int64?

        var description: String { "\(isKeyframe ? "K" : "")\(count)@\(time.map(String.init) ?? "-")" }
    }

    private struct Stream: CustomStringConvertible {
        /// In the order the pictures are stored.
        let pictures: [Picture]
        /// The most pictures stored ahead of one they show after, or a few more: a stream may
        /// promise more room than it uses.
        let reorderDepth: Int
        let spacing: Int64

        var description: String { "depth \(reorderDepth), spacing \(spacing): \(pictures)" }
    }

    /// Groups of pictures that each start at a keyframe. Some start the numbering over, as an
    /// IDR picture does, and their keyframe shows first. The others number on, and up to three
    /// pictures stored after the keyframe show before it, as in an open group. Inside a group
    /// the pictures are stored in shuffled runs of one to five, B-pyramids included. Counts step
    /// by one or two. A packet in twenty has no time, and some repeat the time before theirs.
    private static func stream(using random: inout SeededGenerator) -> Stream {
        var stored: [(shown: Int, count: Int, isKeyframe: Bool)] = []
        var shown = 0
        var count = 0
        for group in 0..<Int.random(in: 1...6, using: &random) {
            let startsOver = group == 0 || Bool.random(using: &random)
            if startsOver { count = 0 }
            let step = Int.random(in: 1...2, using: &random)
            let length = Int.random(in: 1...24, using: &random)
            let pictures = (0..<length).map { index -> (shown: Int, count: Int) in
                defer { count += step }
                return (shown + index, count)
            }
            shown += length
            let leading = startsOver ? 0 : Int.random(in: 0...min(3, length - 1), using: &random)
            stored.append((pictures[leading].shown, pictures[leading].count, true))
            var rest = Array(pictures[..<leading]) + Array(pictures[(leading + 1)...])
            // Pictures that show before the keyframe are stored right after it, before the rest.
            var runs: [[(shown: Int, count: Int)]] = [Array(rest.prefix(leading)).shuffled(using: &random)]
            rest.removeFirst(leading)
            while !rest.isEmpty {
                let run = rest.prefix(Int.random(in: 1...5, using: &random))
                rest.removeFirst(run.count)
                runs.append(run.shuffled(using: &random))
            }
            stored += runs.joined().map { ($0.shown, $0.count, false) }
        }
        let depth = stored.indices.map { index in
            stored[..<index].count { $0.shown > stored[index].shown }
        }.max() ?? 0
        var time: Int64 = Int64.random(in: -5...5, using: &random)
        return Stream(
            pictures: stored.map { picture in
                time += Int64.random(in: 0...4, using: &random)
                return Picture(
                    shown: picture.shown, count: picture.count, isKeyframe: picture.isKeyframe,
                    time: Int.random(in: 0..<20, using: &random) == 0 ? nil : time)
            },
            reorderDepth: depth + Int.random(in: 0...2, using: &random),
            spacing: Int64.random(in: 1...5, using: &random))
    }

    /// A read of `pictures` is a read of a whole group or more, so its pictures show one after
    /// another with none of another read's between them.
    private static func expected(for pictures: ArraySlice<Picture>, spacing: Int64) -> [Int64?] {
        let pictures = Array(pictures)
        let order = pictures.indices.sorted { pictures[$0].shown < pictures[$1].shown }
        var times = [Int64?](repeating: nil, count: pictures.count)
        var last: Int64?
        for (turn, picture) in order.enumerated() {
            guard let time = pictures[turn].time else { continue }
            let shown = last.map { time <= $0 + (spacing - 1) / 2 ? $0 + spacing : time } ?? time
            (times[picture], last) = (shown, shown)
        }
        return times
    }

    /// The show times a read of `pictures` gives, in the order it hands them back.
    private static func read(_ pictures: ArraySlice<Picture>, of stream: Stream) -> [(shown: Int, time: Int64?)] {
        var showTimes = ShowTimesByPictureOrder<Int>(reorderDepth: stream.reorderDepth, spacing: stream.spacing)
        let handedBack = pictures.flatMap {
            showTimes.take($0.shown, count: $0.count, isKeyframe: $0.isKeyframe, time: $0.time)
        }
        return (handedBack + showTimes.finish()).map { ($0.picture, $0.showTime) }
    }

    @Test("every picture comes back once, in the order it is stored, at the time of the packet stored in its place in the show order or a spacing after the picture before, whichever keyframe the read is cut at")
    func picturesShowInTheirTurn() {
        let seed = UInt64(0x706F_6373)
        var random = SeededGenerator(seed: seed)
        for _ in 0..<2_000 {
            let stream = Self.stream(using: &random)
            let pictures = stream.pictures
            let expected = Self.expected(for: pictures[...], spacing: stream.spacing)
            let keyframes = pictures.indices.filter { pictures[$0].isKeyframe }
            let cut = keyframes.randomElement(using: &random) ?? 0

            let whole = Self.read(pictures[...], of: stream)
            let inTwoReads = Self.read(pictures[..<cut], of: stream) + Self.read(pictures[cut...], of: stream)
            let expectedInTwoReads = Self.expected(for: pictures[..<cut], spacing: stream.spacing)
                + Self.expected(for: pictures[cut...], spacing: stream.spacing)

            #expect(whole.map(\.shown) == pictures.map(\.shown), "seed \(seed): \(stream)")
            #expect(whole.map(\.time) == expected, "seed \(seed): \(stream)")
            #expect(inTwoReads.map(\.shown) == pictures.map(\.shown), "seed \(seed), cut at \(cut): \(stream)")
            #expect(inTwoReads.map(\.time) == expectedInTwoReads, "seed \(seed), cut at \(cut): \(stream)")
        }
    }
}
