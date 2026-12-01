import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

@Suite("The runtime under a file's thumbnail")
struct RuntimeLabelProperties {
    /// Read back, the label gives the whole minutes the duration holds: leftover seconds floor,
    /// never spill into the next minute, and a whole hour drops its zero minutes.
    @Test("the label reads back as the whole minutes of the duration, <1m under a minute, and nothing at or below zero")
    func readsBackAsWholeMinutes() throws {
        var random = SeededGenerator(seed: 0x7AB1)
        let edges = [-3600, -1, 0, 1, 59, 60, 61, 3599, 3600, 3601, 3660, 7199, 7200, 86_399, 360_000]
        let seconds = edges + (0..<400).map { _ in Int.random(in: -100...200_000, using: &random) }
        for whole in seconds {
            let duration = Duration.seconds(whole) + .milliseconds(Int.random(in: 0...999, using: &random))
            let label = duration.compactRuntimeLabel
            switch duration.components.seconds {
            case ...0: #expect(label.isEmpty, "\(duration) → \(label)")
            case 1..<60: #expect(label == "<1m", "\(duration) → \(label)")
            default:
                let match = try #require(label.wholeMatch(of: /(?:([1-9]\d*)h)?( )?(?:([1-9]\d?)m)?/), "\(duration) → \(label)")
                let hours = match.output.1.flatMap { Int($0) } ?? 0, minutes = match.output.3.flatMap { Int($0) } ?? 0
                #expect(minutes < 60 && (match.output.2 != nil) == (hours > 0 && minutes > 0), "\(label)")
                #expect(hours * 60 + minutes == Int(duration.components.seconds / 60), "\(duration) → \(label)")
            }
        }
    }
}
