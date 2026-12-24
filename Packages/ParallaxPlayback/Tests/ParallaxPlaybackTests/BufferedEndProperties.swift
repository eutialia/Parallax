import CoreMedia
import ParallaxCoreTestSupport
@testable import ParallaxPlayback
import Testing

/// How far the buffer around the playhead reaches, over generated loaded ranges.
@Suite("Buffered end — properties")
struct BufferedEndProperties {
    /// Two ranges with a gap of a second or more between them, in the timescales AVPlayer lists
    /// ranges in: a seek's own, a video track's, and its clock's.
    private static func ranges(using random: inout SeededGenerator) -> [CMTimeRange] {
        let scale: Int64 = [600, 24_000, 90_000, 1_000_000_000].randomElement(using: &random)!
        let first = Int64.random(in: 0...7_200 * scale, using: &random)
        let firstEnd = first + Int64.random(in: scale...60 * scale, using: &random)
        let second = firstEnd + Int64.random(in: scale...60 * scale, using: &random)
        let secondEnd = second + Int64.random(in: scale...60 * scale, using: &random)
        return [(first, firstEnd), (second, secondEnd)].map { start, end in
            CMTimeRange(start: CMTime(value: start, timescale: CMTimeScale(scale)),
                        end: CMTime(value: end, timescale: CMTimeScale(scale)))
        }
    }

    /// AVPlayer's running clock: whole nanoseconds, the rest cut off.
    private static func clock(at time: CMTime) -> CMTime {
        CMTimeConvertScale(time, timescale: 1_000_000_000, method: .roundTowardZero)
    }

    @Test("playback that starts where a loaded range starts has that range's buffer")
    func theRangeAPlayheadStartsOnIsItsBuffer() {
        var random = SeededGenerator(seed: 0x6275_6666)
        for _ in 0..<2_000 {
            let ranges = Self.ranges(using: &random)
            for range in ranges {
                #expect(AVKitEngine.bufferedEnd(in: ranges, at: range.start) == range.end, "\(range)")
                #expect(AVKitEngine.bufferedEnd(in: ranges, at: Self.clock(at: range.start)) == range.end, "\(range)")
            }
        }
    }

    @Test("a playhead a microsecond or more from a range's edge has a buffer exactly when a range holds it")
    func onlyTheRangeUnderThePlayheadCounts() {
        var random = SeededGenerator(seed: 0x656E_6473)
        let microsecond = CMTime(value: 1, timescale: 1_000_000)
        for _ in 0..<2_000 {
            let ranges = Self.ranges(using: &random)
            for range in ranges {
                let inside = CMTime(
                    seconds: .random(in: range.start.seconds + 0.001...range.end.seconds - 0.001, using: &random),
                    preferredTimescale: 1_000_000_000)
                #expect(AVKitEngine.bufferedEnd(in: ranges, at: inside) == range.end, "\(range)")
                #expect(AVKitEngine.bufferedEnd(in: ranges, at: range.end) == nil, "\(range)")
                #expect(AVKitEngine.bufferedEnd(in: ranges, at: Self.clock(at: range.start - microsecond)) == nil, "\(range)")
            }
        }
    }
}
