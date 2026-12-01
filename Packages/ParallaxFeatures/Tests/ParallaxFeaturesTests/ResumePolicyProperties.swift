import CoreMedia
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxFeatures

@Suite("Where a saved position resumes")
struct ResumePolicyProperties {
    private static let cases = 2000

    /// Runtimes and positions crowd the window's edges, where an off-by-one lives.
    private static func sample(_ random: inout SeededGenerator) -> (ticks: Int64, runtime: Duration?) {
        let runtimeSeconds = [0, 1, 100, 7200, Int.random(in: 1...20_000, using: &random)].randomElement(using: &random)!
        let runtime: Duration? = Int.random(in: 0..<4, using: &random) == 0 ? nil : .seconds(runtimeSeconds)
        let edge = [0, ResumePolicy.floorSeconds, ResumePolicy.ceilingFraction * Double(runtimeSeconds),
                    Double.random(in: 0...Double(runtimeSeconds) * 1.2, using: &random)].randomElement(using: &random)!
        let seconds = max(0, edge + [-0.001, 0, 0.001, 0, 0].randomElement(using: &random)!)
        return (Int64((seconds * ResumePolicy.ticksPerSecond).rounded()), runtime)
    }

    @Test("a position resumes exactly where it was saved, if it is at least 5 s in and at most 95% through a known runtime; otherwise playback starts over")
    func resumesInsideTheWindowOnly() {
        var random = SeededGenerator(seed: 0x72_6573)
        for _ in 0..<Self.cases {
            let (ticks, runtime) = Self.sample(&random)
            let seconds = Double(ticks) / ResumePolicy.ticksPerSecond
            let runtimeSeconds = runtime.map { Double($0.components.seconds) } ?? 0
            let inWindow = runtimeSeconds > 0 && seconds >= 5 && seconds <= 0.95 * runtimeSeconds

            let resumed = ResumePolicy.resumeStartTime(positionTicks: ticks, runtime: runtime)

            #expect((resumed != nil) == inWindow, "\(seconds) s of \(String(describing: runtime))")
            if let resumed {
                #expect(abs(resumed.seconds - seconds) <= 1.0 / 600, "\(seconds) s of \(String(describing: runtime))")
            }
        }
    }
}
