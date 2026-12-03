import ParallaxCoreTestSupport
import ParallaxPlayback
import Testing
@testable import ParallaxFeatures

/// `EmptyStretchLanding` over generated stretches, as a delivery reports them: in time order
/// with none touching another, and the last sometimes running to the end of the file.
@Suite("Where playback lands past an empty stretch")
struct EmptyStretchLandingProperties {
    private static let cases = 3000

    private struct Film: CustomStringConvertible {
        let stretches: [EmptyStretch]
        let duration: Double

        var description: String {
            "\(duration) s: \(stretches.map { "\($0.start / .seconds(1))..<\($0.end.map { "\($0 / .seconds(1))" } ?? "end")" })"
        }

        func stretch(holding moment: Double) -> EmptyStretch? {
            stretches.first { $0.start / .seconds(1) <= moment && moment < ($0.end.map { $0 / .seconds(1) } ?? .infinity) }
        }

        /// The stretch a seek to `moment` is moved out of: not one it is a hair from the end of.
        func stretch(seekingInto moment: Double) -> EmptyStretch? {
            stretch(holding: moment + EmptyStretchLanding.endTolerance)
                .flatMap { $0.start / .seconds(1) <= moment ? $0 : nil }
        }
    }

    /// Whole seconds, so a moment generated on a stretch's edge is exactly on it. A stretch
    /// may end past the duration, as one whose next keyframe is the file's last picture can.
    private static func film(_ random: inout SeededGenerator) -> Film {
        var stretches: [EmptyStretch] = []
        var at = Int.random(in: 0...5, using: &random)
        for _ in 0..<Int.random(in: 0...4, using: &random) {
            let end = at + Int.random(in: 1...6, using: &random)
            stretches.append(EmptyStretch(start: .seconds(at), end: .seconds(end)))
            at = end + Int.random(in: 1...6, using: &random)
        }
        if Int.random(in: 0..<3, using: &random) == 0 { stretches.append(EmptyStretch(start: .seconds(at), end: nil)) }
        return Film(stretches: stretches, duration: Double(Int.random(in: 0...(at + 6), using: &random)))
    }

    /// On a half second, or a hair either side of one: within the tolerance of a stretch's
    /// end, and just outside it.
    private static func moment(_ random: inout SeededGenerator) -> Double {
        let half = Double(Int.random(in: 0...60, using: &random)) / 2
        return max(half + [0, 0, -0.001, -0.004, -0.006, 0.001].randomElement(using: &random)!, 0)
    }

    private static func landing(to target: Double, from position: Double, in film: Film) -> Double? {
        EmptyStretchLanding.landing(seekingTo: target, from: position, in: film.stretches, duration: film.duration)
    }

    @Test("a seek forward into a stretch, or to where playback is, lands at the stretch's end or the film's, whichever comes first and only if it lies ahead; one to a moment in no stretch lands nowhere else; and a landing lands nowhere else again")
    func forwardLandsPastTheStretch() {
        var random = SeededGenerator(seed: 0x1A_4D_17)
        for _ in 0..<Self.cases {
            let film = Self.film(&random)
            let target = Self.moment(&random)
            let position = target - Double(Int.random(in: 0...10, using: &random)) / 2
            let landing = Self.landing(to: target, from: position, in: film)

            if let stretch = film.stretch(seekingInto: target) {
                let end = min(stretch.end.map { $0 / .seconds(1) } ?? .infinity, film.duration)
                #expect(landing == (end > target ? end : nil), "\(target) from \(position) in \(film)")
            } else {
                #expect(landing == nil, "\(target) from \(position) in \(film)")
            }
            if let landing {
                #expect(Self.landing(to: landing, from: position, in: film) == nil, "\(target) from \(position) in \(film)")
            }
        }
    }

    @Test("a seek backward into a stretch lands as far before it as the target is before its end, and no further back than the end of the stretch before it; at the stretch's own end when it opens the film; and one to a moment in no stretch lands nowhere else")
    func backwardCrossesOneStretch() {
        var random = SeededGenerator(seed: 0x2B_5E_28)
        for _ in 0..<Self.cases {
            let film = Self.film(&random)
            let target = Self.moment(&random)
            let position = target + Double(Int.random(in: 1...10, using: &random)) / 2
            let landing = Self.landing(to: target, from: position, in: film)

            guard let stretch = film.stretch(seekingInto: target) else {
                #expect(landing == nil, "\(target) from \(position) in \(film)")
                continue
            }
            let (start, end) = (stretch.start / .seconds(1), min(stretch.end.map { $0 / .seconds(1) } ?? .infinity, film.duration))
            guard end > target else {
                // Past the film's end, where nothing lies either way.
                #expect(landing == nil, "\(target) from \(position) in \(film)")
                continue
            }
            guard start > 0 else {
                #expect(landing == end, "\(target) from \(position) in \(film)")
                continue
            }
            let before = film.stretches.last { $0.start / .seconds(1) < start }.flatMap(\.end).map { $0 / .seconds(1) } ?? 0
            #expect(landing == max(start - (end - target), before), "\(target) from \(position) in \(film)")
            if let landing {
                let passed = film.stretches.contains { landing < $0.start / .seconds(1) && $0.start / .seconds(1) < start }
                #expect(!passed, "\(target) from \(position) in \(film) landed at \(landing)")
            }
            if let landing {
                #expect(landing < start, "\(target) from \(position) in \(film) landed at \(landing)")
                #expect(film.stretch(seekingInto: landing) == nil, "\(target) from \(position) in \(film) landed at \(landing)")
            }
        }
    }

    @Test("the bar's marks cover exactly the moments of the film that a stretch holds, each mark on the track and none of no width")
    func marksCoverTheStretches() {
        var random = SeededGenerator(seed: 0x3A_2C_09)
        for _ in 0..<Self.cases {
            let film = Self.film(&random)
            let marks = EmptyStretchLanding.fractions(of: film.stretches, duration: film.duration)

            #expect(marks.allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= 1 && $0.lowerBound < $0.upperBound }, "\(film)")
            guard film.duration > 0 else {
                #expect(marks.isEmpty, "\(film)")
                continue
            }
            for half in 0..<Int(film.duration * 2) {
                // The middle of each quarter second, clear of every edge.
                let moment = Double(half) / 2 + 0.25
                let marked = marks.contains { $0.lowerBound * film.duration < moment && moment < $0.upperBound * film.duration }
                #expect(marked == (film.stretch(holding: moment) != nil), "\(moment) in \(film) marked \(marks)")
            }
        }
    }
}
