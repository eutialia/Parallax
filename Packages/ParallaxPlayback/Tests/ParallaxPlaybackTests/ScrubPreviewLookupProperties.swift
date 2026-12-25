import Foundation
import ParallaxCoreTestSupport
@testable import ParallaxPlayback
import Testing

/// Keyframe-snapping invariants.
@Suite("Scrub preview lookup properties")
struct ScrubPreviewLookupProperties {
    @Test("keyframeIndex picks the latest keyframe at or before target time, or 0 before the first, and is idempotent")
    func keyframeSnapInvariants() throws {
        var rng = SeededGenerator(seed: 0x4B46_534E_4150)
        #expect(BridgeSession.keyframeIndex(at: .seconds(5), start: 0, in: []) == nil)

        for _ in 0..<1_000 {
            let count = Int.random(in: 1...40, using: &rng)
            let start = Int64.random(in: 0...10_000_000_000, using: &rng)
            var t = start
            var keyframes: [IndexedKeyframe] = []
            for i in 0..<count {
                keyframes.append(IndexedKeyframe(time: t, position: Int64(i * 4096)))
                t += Int64.random(in: 500_000_000...5_000_000_000, using: &rng)
            }
            let totalDuration = Double(t - start) / 1e9
            let probes: [Duration] = [
                .zero,
                .seconds(-5),
                .seconds(totalDuration * 0.5),
                .seconds(totalDuration + 10),
                .milliseconds(Int.random(in: 0...Int((totalDuration * 1200) + 1), using: &rng)),
            ]
            for probe in probes {
                let index = try #require(BridgeSession.keyframeIndex(at: probe, start: start, in: keyframes))
                #expect(keyframes.indices.contains(index))
                let offsetNs = Int64(max(0, Double(probe.components.seconds) * 1e9 + Double(probe.components.attoseconds) / 1e9))
                let fileTime = start + offsetNs
                if fileTime < keyframes[0].time {
                    #expect(index == 0)
                } else {
                    #expect(keyframes[index].time <= fileTime)
                    if index + 1 < keyframes.count {
                        #expect(keyframes[index + 1].time > fileTime)
                    }
                }
                // Idempotency: querying at the snapped keyframe's own player time returns the same index.
                let snappedPlayerTime = Duration.nanoseconds(max(0, keyframes[index].time - start))
                #expect(BridgeSession.keyframeIndex(at: snappedPlayerTime, start: start, in: keyframes) == index)
            }
        }
    }
}
