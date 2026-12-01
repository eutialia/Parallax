import Foundation
import JellyfinAPI
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxJellyfin

@Suite("Which skip and next-episode segments the player gets")
struct MediaSegmentProperties {
    /// Bounds at zero, under a microsecond apart, level, and inverted, as well as real spans.
    private static func span(_ random: inout SeededGenerator) -> (start: Int?, end: Int?) {
        let start = Gen.pick([0, 1, 9, 10, 900, 9_000_000_000], &random) + Int.random(in: 0...1, using: &random) * Int.random(in: 0...99_999_999_999, using: &random)
        let end = Bool.random(using: &random)
            ? start + Gen.pick([-10, -1, 0, 1, 9, 10, 11, 9_000_000_000], &random)
            : Int.random(in: 0...99_999_999_999, using: &random)
        return (Gen.maybe(start, &random, nilOneIn: 5), Gen.maybe(end, &random, nilOneIn: 5))
    }

    /// A span the playhead can never fall inside would draw a Skip that never triggers.
    @Test("a segment maps exactly when it has an id and starts a microsecond or more before its end, keeping its kind and its bounds to the microsecond")
    func mapping() throws {
        var random = SeededGenerator(seed: 0x5E6E)
        for _ in 0..<2_000 {
            let (start, end) = Self.span(&random)
            let type = Gen.maybe(Gen.pick(MediaSegmentType.allCases, &random), &random)
            let dto = MediaSegmentDto(endTicks: end, id: Gen.maybe("seg", &random, nilOneIn: 8), itemID: "item",
                                      startTicks: start, type: type)
            let segment = dto.toMediaSegment()
            guard let id = dto.id, let start, let end, end / 10 > start / 10 else {
                #expect(segment == nil, "\(String(describing: dto.startTicks))…\(String(describing: dto.endTicks))")
                continue
            }
            let mapped = try #require(segment)
            let kind: MediaSegmentKind = switch type {
            case .intro?: .intro
            case .outro?: .outro
            case .recap?: .recap
            case .preview?: .preview
            case .commercial?: .commercial
            case .unknown?, nil: .unknown
            }
            #expect(mapped.id == id && mapped.kind == kind)
            #expect(mapped.contains(seconds: mapped.startSeconds), "\(start)…\(end) holds no moment")
            for (bound, ticks) in [(mapped.start, start), (mapped.end, end)] {
                #expect(bound <= .nanoseconds(ticks * 100) && .nanoseconds(ticks * 100) < bound + .microseconds(1))
                #expect(bound.components.attoseconds % 1_000_000_000_000 == 0)
            }
        }
    }

    @Test("an intro or recap offers Skip, an outro offers the next episode, and nothing else offers a button")
    func playerActions() {
        for kind in MediaSegmentKind.allCases {
            let action: MediaSegmentAction? = switch kind {
            case .intro, .recap: .skip
            case .outro: .nextEpisode
            case .preview, .commercial, .unknown: nil
            }
            #expect(kind.playerAction == action, "\(kind)")
        }
    }

    /// The playhead leaving at the end instant already counts as past the segment.
    @Test("a segment holds every moment from its start up to, not including, its end")
    func halfOpen() {
        var random = SeededGenerator(seed: 0xC047)
        for _ in 0..<500 {
            let start = Int.random(in: 0...7_200, using: &random)
            let end = start + Int.random(in: 1...20, using: &random)
            let segment = MediaSegment(id: "s", kind: .intro, start: .seconds(start), end: .seconds(end))
            for quarter in (start * 4 - 3)...(end * 4 + 3) {
                #expect(segment.contains(seconds: Double(quarter) / 4) == (start * 4 <= quarter && quarter < end * 4))
            }
        }
    }

    @Test("a segment's seconds are its bounds to the nanosecond")
    func seconds() {
        var random = SeededGenerator(seed: 0x5EC5)
        for _ in 0..<500 {
            let start = Int64.random(in: 0...14_400_000_000_000, using: &random)
            let end = start + Int64.random(in: 1...600_000_000_000, using: &random)
            let segment = MediaSegment(id: "s", kind: .outro, start: .nanoseconds(start), end: .nanoseconds(end))
            #expect(abs(segment.startSeconds - Double(start) / 1e9) < 1e-9)
            #expect(abs(segment.endSeconds - Double(end) / 1e9) < 1e-9)
        }
    }
}
