import Foundation
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxCore

/// The launch animation's building blocks: its easing curves, keyframe tracks, stage geometry,
/// ring polyline and clock. The keyframes themselves are the design handoff's spec, pinned
/// literally in `LaunchFrameTests`.
@Suite("How the launch animation's curves, tracks, stage, ring and clock behave")
struct LaunchTimelineProperties {
    private static let runs = 400

    /// The handoff's formulas, written out independently of the implementation.
    private static func spec(_ ease: LaunchEase, _ u: Double) -> Double {
        switch ease {
        case .inOut: u < 0.5 ? 4 * u * u * u : 1 - (2 - 2 * u) * (2 - 2 * u) * (2 - 2 * u) / 2
        case .out: 1 - (1 - u) * (1 - u) * (1 - u)
        case .in: u * u * u
        case .inExpo: u == 0 ? 0 : exp2(10 * u - 10)
        case .outBack: 1 + 2.9 * (u - 1) * (u - 1) * (u - 1) + 1.9 * (u - 1) * (u - 1)
        }
    }

    private static let eases: [LaunchEase] = [.inOut, .out, .in, .inExpo, .outBack]

    @Test("every curve starts at 0, ends at 1, and follows the handoff's formula between")
    func easings() {
        var random = SeededGenerator(seed: 0xEA5E)
        for ease in Self.eases {
            #expect(abs(ease(0)) < 1e-12 && abs(ease(1) - 1) < 1e-12, "\(ease)")
            for _ in 0..<Self.runs {
                let u = Gen.pick([0.5, 0.25, 0.75, Double.random(in: 0...1, using: &random)], &random)
                #expect(abs(ease(u) - Self.spec(ease, u)) < 1e-12, "\(ease) at \(u)")
            }
        }
    }

    @Test("a track holds its first value before its first stop and its last after, hits every stop, and eases into each with that stop's curve; an empty one is 0")
    func tracks() {
        var random = SeededGenerator(seed: 0x7AC6)
        for _ in 0..<Self.runs {
            var t = Double.random(in: -1...1, using: &random)
            let stops = (0..<Int.random(in: 1...5, using: &random)).map { _ in
                defer { t += Double.random(in: 0.05...2, using: &random) }
                return LaunchKeyStop(t: t, v: Double.random(in: -50...50, using: &random), ease: Gen.pick(Self.eases, &random))
            }
            let first = stops.first!, last = stops.last!
            #expect(launchTrack(first.t - Double.random(in: 0...5, using: &random), stops) == first.v)
            #expect(launchTrack(last.t + Double.random(in: 0...5, using: &random), stops) == last.v)
            for stop in stops { #expect(abs(launchTrack(stop.t, stops) - stop.v) < 1e-9) }
            for (a, b) in zip(stops, stops.dropFirst()) {
                let u = Double.random(in: 0...1, using: &random)
                let at = a.t + (b.t - a.t) * u
                #expect(abs(launchTrack(at, stops) - (a.v + (b.v - a.v) * b.ease((at - a.t) / (b.t - a.t)))) < 1e-9)
            }
            #expect(launchTrack(t, []) == 0)
        }
    }

    /// A stage of any shape the app runs on, the spec's own canvas among them.
    private static func stage(_ random: inout SeededGenerator) -> (width: Double, height: Double) {
        let sizes: [(Double, Double)] = [(1920, 1080), (402, 874), (874, 402), (1024, 1366), (320, 568), (1366, 1024), (3840, 2160)]
        return Int.random(in: 0..<3, using: &random) == 0
            ? Gen.pick(sizes, &random)
            : (Double.random(in: 200...4000, using: &random), Double.random(in: 200...4000, using: &random))
    }

    /// The reveal has to clear the corners of a phone, a tablet and a television alike, with the
    /// margin the handoff drew on 16:9.
    @Test("a stage's unit is its short side over 1080, and the adapted iris clears its corners with the spec's margin, which on the spec's canvas is the authored scale")
    func stages() {
        var random = SeededGenerator(seed: 0x57A6)
        let specCorner = (1920.0 * 1920.0 + 1080.0 * 1080.0).squareRoot() / 2
        let specMargin = LaunchStageMetrics.specIrisTargetScale * LaunchStageMetrics.irisInnerRadius / specCorner
        for _ in 0..<Self.runs {
            let (width, height) = Self.stage(&random)
            let unit = LaunchStageMetrics.unit(width: width, height: height)
            #expect(unit == min(width, height) / LaunchStageMetrics.referenceMinDimension)
            let target = LaunchStageMetrics.irisTargetScale(width: width, height: height)
            let corner = (width * width + height * height).squareRoot() / 2
            #expect(abs(target * LaunchStageMetrics.irisInnerRadius * unit / corner - specMargin) < 1e-9, "\(width)×\(height)")
        }
        #expect(abs(LaunchStageMetrics.irisTargetScale(width: 1920, height: 1080) - LaunchStageMetrics.specIrisTargetScale) < 1e-9)
    }

    /// A sub-pixel scale on the ramp's first frame would punch a speck through the field; a
    /// feather wider than the smallest hole would invert the rim's gradient.
    @Test("the hole is sealed until the iris scale passes 1.001, then is the inner radius times the scale, and the rim feather fits inside the smallest hole")
    func irisHole() {
        var random = SeededGenerator(seed: 0x1215)
        for _ in 0..<Self.runs {
            let scale = Gen.pick([0, 1, 1.001, 1.001 + 1e-9, Double.random(in: 0...20, using: &random)], &random)
            let radius = LaunchStageMetrics.clipRadius(forIrisScale: scale)
            #expect(radius == (scale > 1.001 ? LaunchStageMetrics.irisInnerRadius * scale : 0), "\(scale)")
        }
        #expect(LaunchStageMetrics.irisFeather > 0 && LaunchStageMetrics.irisFeather < LaunchStageMetrics.irisInnerRadius)
    }

    private static func gap(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }

    @Test("a ring has one point per segment plus its end, stays within the two harmonics' bound of its radius, is a circle at no wobble, closes at one turn and not past it, and loops over a 2π phase")
    func rings() {
        var random = SeededGenerator(seed: 0x6146)
        for _ in 0..<Self.runs {
            let center = SIMD2(Double.random(in: -500...500, using: &random), Double.random(in: -500...500, using: &random))
            let radius = Double.random(in: 1...400, using: &random)
            let wobble = Gen.pick([0, LaunchStageMetrics.baseWobble, Double.random(in: 0...0.2, using: &random)], &random)
            let turns = Gen.pick([1, 1.06, Double.random(in: 1.01...1.5, using: &random)], &random)
            let seed = Gen.pick([LaunchStageMetrics.mainSeed, LaunchStageMetrics.ghostSeed, Double.random(in: 0...10, using: &random)], &random)
            let phase = Double.random(in: 0...(2 * .pi), using: &random)
            let segments = Gen.pick([1, 8, 144, Int.random(in: 2...400, using: &random)], &random)
            let points = LaunchRingGeometry.points(center: center, radius: radius, turns: turns, wobble: wobble,
                                                   seed: seed, phase: phase, segments: segments)
            #expect(points.count == segments + 1)
            for point in points {
                let distance = Self.gap(point, center)
                #expect(distance <= radius * (1 + 1.45 * wobble) + 1e-9 && distance >= radius * (1 - 1.45 * wobble) - 1e-9)
                if wobble == 0 { #expect(abs(distance - radius) < 1e-9) }
            }
            let closed = Self.gap(points.first!, points.last!) < 1e-9
            #expect(closed == (turns == 1), "turns \(turns)")
            let looped = LaunchRingGeometry.points(center: center, radius: radius, turns: turns, wobble: wobble,
                                                   seed: seed, phase: phase + 2 * .pi, segments: segments)
            #expect(zip(points, looped).allSatisfy { Self.gap($0, $1) < 1e-9 })
        }
    }

    /// When background work finishes, measured on the story clock: before the hold point, on a
    /// breath's boundary, inside a breath, or not yet.
    private static func release(_ random: inout SeededGenerator) -> Double? {
        let hold = LaunchClock.holdStart, breath = LaunchClock.breathLength
        return switch Int.random(in: 0..<5, using: &random) {
        case 0: nil
        case 1: Double.random(in: 0...hold, using: &random)
        case 2: hold + Double(Int.random(in: 1...4, using: &random)) * breath + Gen.pick([-1e-12, 0, 1e-12], &random)
        default: hold + Double.random(in: 0.001...(5 * breath), using: &random)
        }
    }

    /// A launch that finishes loading before the hold point skips the hold, so launch time
    /// tracks loading time; one that finishes during a breath completes it, never exits mid-pulse.
    @Test("the hold is the whole breaths that cover the release, none before the hold point; the story runs at the intro pace, breathes at the hold point, then runs at the reveal pace to the end, and is complete exactly when it has played out")
    func clock() {
        var random = SeededGenerator(seed: 0xC10C)
        let hold = LaunchClock.holdStart, breath = LaunchClock.breathLength
        for _ in 0..<Self.runs {
            let release = Self.release(&random)
            if let release {
                let length = LaunchClock.holdLength(releasedAtRawTime: release)
                #expect((length / breath).rounded() * breath == length, "release at \(release)")
                #expect(release <= hold || (length >= release - hold - 1e-9 && length - breath < release - hold - 1e-9), "release at \(release)")
            }
            var previous: (elapsed: Double, story: Double, phase: Double?)?
            for step in 0...60 {
                let elapsed = Double(step) * 0.1 + Double.random(in: 0..<0.1, using: &random)
                let (story, phase) = LaunchClock.position(elapsed: elapsed, releasedAtRawTime: release)
                #expect(story >= (previous?.story ?? 0) - 1e-12 && story <= LaunchClock.activeEnd)
                if let previous, let phase, let before = previous.phase {
                    let advanced = ((elapsed - previous.elapsed) * LaunchClock.speed / breath).truncatingRemainder(dividingBy: 1)
                    #expect(abs((phase - before + 1).truncatingRemainder(dividingBy: 1) - advanced) < 1e-9)
                }
                if let previous, phase == nil, previous.phase == nil, previous.story > hold, story < LaunchClock.activeEnd {
                    #expect(abs(story - previous.story - (elapsed - previous.elapsed) * LaunchClock.revealSpeed) < 1e-9)
                }
                if elapsed * LaunchClock.speed <= hold { #expect(story == elapsed * LaunchClock.speed && phase == nil) }
                if let phase { #expect(story == hold && phase >= 0 && phase < 1) }
                if release == nil { #expect(story <= hold) }
                let complete = LaunchClock.isComplete(elapsed: elapsed, releasedAtRawTime: release)
                if complete { #expect(story >= LaunchClock.activeEnd - 1e-9) }
                if story < LaunchClock.activeEnd - 1e-9 { #expect(complete == false, "\(elapsed) s, release \(String(describing: release))") }
                previous = (elapsed, story, phase)
            }
        }
    }
}
