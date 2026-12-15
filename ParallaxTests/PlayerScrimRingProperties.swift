import Foundation
import Testing
@testable import Parallax

/// The loading ring's arc grows head-first, shrinks tail-first, and spins. Two shipped versions
/// broke here: the first teleported the head 172° every cycle, the next the tail
/// ("the tail skips half of the circle", rejected on device).
@Suite("The loading ring's arc")
@MainActor
struct PlayerScrimRingProperties {
    private nonisolated static let period = PlayerScrimRing.dashPeriod

    /// The ring draws at `timeIntervalSinceReferenceDate`, so the windows start at zero and at
    /// the kind of time a device reads today.
    private nonisolated static let windowStarts: [TimeInterval] = [0, period * 7.5, 817_000_000, 817_000_000 + period / 2]

    /// One-millisecond steps across four cycles, plus the half-cycle and loop seams and a hair
    /// either side of each.
    private static func instants(from start: TimeInterval) -> [TimeInterval] {
        let base = (start / period).rounded(.down) * period
        let steps = stride(from: 0.0, through: period * 4, by: 0.001).map { base + $0 }
        let seams = (1...8).flatMap { half in
            let seam = base + period * Double(half) / 2
            return [seam - 0.0005, seam, seam + 0.0005]
        }
        return (steps + seams).sorted()
    }

    private static func tail(_ t: TimeInterval) -> Double { PlayerScrimRing.arcRotation(t) }
    private static func head(_ t: TimeInterval) -> Double {
        PlayerScrimRing.arcRotation(t) + PlayerScrimRing.arcSweep(t) * 360
    }

    /// Degrees an end moved forward round the circle; a step backward reads as nearly 360.
    private static func forwardStep(_ from: Double, _ to: Double) -> Double {
        let step = (to - from).truncatingRemainder(dividingBy: 360)
        return step < 0 ? step + 360 : step
    }

    @Test("both ends of the arc only ever move forward, never more than a degree a millisecond, across every seam",
          arguments: windowStarts)
    func bothEndsMoveForwardSmoothly(start: TimeInterval) {
        let instants = Self.instants(from: start)
        for (earlier, later) in zip(instants, instants.dropFirst()) {
            let tailStep = Self.forwardStep(Self.tail(earlier), Self.tail(later))
            let headStep = Self.forwardStep(Self.head(earlier), Self.head(later))
            #expect(tailStep < 1, "the tail moved \(tailStep)° from \(earlier) to \(later)")
            #expect(headStep < 1, "the head moved \(headStep)° from \(earlier) to \(later)")
        }
    }

    @Test("the arc is longest at the half-cycle, shortest at the loop, and never the whole circle or nothing",
          arguments: windowStarts)
    func sweepBreathes(start: TimeInterval) {
        let base = (start / Self.period).rounded(.down) * Self.period
        let longest = PlayerScrimRing.arcSweep(base + Self.period / 2)
        let shortest = PlayerScrimRing.arcSweep(base + Self.period)
        for t in Self.instants(from: start) {
            let sweep = PlayerScrimRing.arcSweep(t)
            #expect(sweep <= longest + 1e-6 && sweep >= shortest - 1e-6, "\(t)")
        }
        #expect(shortest > 0 && longest < 1)
    }
}
