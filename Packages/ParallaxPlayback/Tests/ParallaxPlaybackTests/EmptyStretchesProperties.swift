import ParallaxCoreTestSupport
import Testing
@testable import ParallaxPlayback

/// `EmptyStretches.merged` over generated spans, held to the plain reading: a moment is in a
/// stretch when some span taken holds it.
@Suite("EmptyStretches — properties")
struct EmptyStretchesProperties {
    private typealias Span = EmptyStretches.Span

    /// Spans on a line 40 long, some of no length, some touching or inside others, and one in
    /// six running to the end of the file.
    private static func spans(using random: inout SeededGenerator) -> [Span] {
        (0..<Int.random(in: 0...8, using: &random)).map { _ in
            let start = Int64.random(in: 0..<40, using: &random)
            let length = Int64.random(in: 0...12, using: &random)
            return Span(start: start, end: Int.random(in: 0..<6, using: &random) == 0 ? .max : start + length)
        }
    }

    @Test("the spans taken come back in time order with none touching another, and hold exactly the moments some span taken holds")
    func mergedSpansHoldWhatWasTaken() {
        let seed = UInt64(0x656D_7074)
        var random = SeededGenerator(seed: seed)
        for _ in 0..<2_000 {
            let taken = Self.spans(using: &random)
            let merged = taken.reduce(into: [Span]()) { $0 = EmptyStretches.merged($0, with: $1) }

            #expect(merged.allSatisfy { $0.start < $0.end }, "seed \(seed): \(taken)")
            #expect(zip(merged, merged.dropFirst()).allSatisfy { $0.end < $1.start }, "seed \(seed): \(taken) gave \(merged)")
            for moment in Int64(0)..<60 {
                let held = taken.contains { $0.start <= moment && moment < $0.end }
                #expect(merged.contains { $0.start <= moment && moment < $0.end } == held, "seed \(seed), moment \(moment): \(taken) gave \(merged)")
            }
        }
    }
}
