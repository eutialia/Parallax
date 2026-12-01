import ParallaxCoreTestSupport
import Testing
@testable import ParallaxPlayback

/// `VideoSpanRead` over generated runs of packets, held to the rule stated by index: take the
/// video packets from the first keyframe at or after the span's start, and stop at the first
/// keyframe at or after its end once the sink has enough, or later where it first has, or at the
/// first keyframe 2 s past the end, whichever comes first.
@Suite("VideoSpanRead — properties")
struct VideoSpanReadProperties {
    private struct Packet: CustomStringConvertible {
        let isVideo: Bool
        /// A video keyframe's time in the index. Nil for any other packet.
        let listedTime: Int64?
        /// The time the keyframe reads with: its listed time, or nil for some keyframes.
        let keyframeTime: Int64?

        var description: String { isVideo ? keyframeTime.map { "K\($0 / 1_000_000)ms" } ?? "v" : "a" }
    }

    private struct Run: CustomStringConvertible {
        let packets: [Packet]
        let lower: Int64
        let upper: Int64
        /// The sink has enough for every packet after this one. -1 from the start, nil never.
        let satisfiedAfter: Int?

        func isSatisfied(at index: Int) -> Bool { satisfiedAfter.map { index > $0 } ?? false }

        var description: String {
            "\(lower)..<\(upper), satisfied after \(String(describing: satisfiedAfter)): \(packets)"
        }
    }

    /// Keyframes half a second to three seconds apart, so the 2 s run-on lands on, between and
    /// past them. The span's ends are listed keyframe times, or open; a keyframe that reads with
    /// no time can be the end, so the first one that does can already be past the run-on.
    private static func run(using random: inout SeededGenerator) -> Run {
        var time: Int64 = 0
        let packets = (0..<Int.random(in: 0...60, using: &random)).map { _ -> Packet in
            guard Int.random(in: 0..<10, using: &random) < 7 else { return Packet(isVideo: false, listedTime: nil, keyframeTime: nil) }
            guard Int.random(in: 0..<5, using: &random) == 0 else { return Packet(isVideo: true, listedTime: nil, keyframeTime: nil) }
            time += Int64.random(in: 1...6, using: &random) * 500_000_000
            return Packet(isVideo: true, listedTime: time, keyframeTime: Int.random(in: 0..<4, using: &random) == 0 ? nil : time)
        }
        let times = [Int64.min] + packets.compactMap(\.listedTime) + [Int64.max]
        let from = Int.random(in: 0..<times.count - 1, using: &random)
        let to = Int.random(in: from + 1..<times.count, using: &random)
        let satisfiedAfter: Int? = switch Int.random(in: 0..<4, using: &random) {
        case 0: nil
        case 1: -1
        default: Int.random(in: 0...max(packets.count, 1), using: &random)
        }
        return Run(packets: packets, lower: times[from], upper: times[to], satisfiedAfter: satisfiedAfter)
    }

    @Test("a video span's read takes every video packet from its first keyframe, stops at its end once the sink has enough, and goes on no more than 2 s past it")
    func readTakesItsSpanAndRunsOnSoFar() {
        let seed = UInt64(0x7370_616E)
        var random = SeededGenerator(seed: seed)
        for _ in 0..<2_000 {
            let run = Self.run(using: &random)
            let keyframe = { (index: Int) in run.packets[index].isVideo ? run.packets[index].keyframeTime : nil }
            let indices = run.packets.indices
            let start = indices.first { keyframe($0).map { $0 >= run.lower } ?? false }
            let end = indices.first { keyframe($0).map { $0 >= run.upper } ?? false }
            let stop = end.map { end in
                run.isSatisfied(at: end) || keyframe(end)! - run.upper >= 2_000_000_000 ? end : indices.first {
                    $0 > end && (run.isSatisfied(at: $0) || keyframe($0).map { $0 - run.upper >= 2_000_000_000 } ?? false)
                }
            } ?? nil
            let expected = start.map { start in
                indices.filter { $0 >= start && $0 < (stop ?? run.packets.count) && run.packets[$0].isVideo }
            } ?? []

            var read = VideoSpanRead(from: run.lower, to: run.upper)
            var taken: [Int] = []
            var stopped: Int?
            for (index, packet) in run.packets.enumerated() {
                let step = read.next(
                    isVideo: packet.isVideo, keyframeTime: packet.keyframeTime, satisfied: run.isSatisfied(at: index))
                if step == .stop {
                    stopped = index
                    break
                }
                if step == .take { taken.append(index) }
            }

            #expect(stopped == stop, "seed \(seed): \(run)")
            #expect(taken == expected, "seed \(seed): \(run)")
        }
    }
}
