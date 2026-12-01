import ParallaxCoreTestSupport
import ParallaxFeatures
import Testing

/// Every fraction the scrub bar draws is clamped onto the track, whatever a beat, a preview or a
/// drag off the end of the bar hands it.
@Suite("A fraction along the track")
struct UnitIntervalProperties {
    private static let cases = 3000

    private static func value(_ random: inout SeededGenerator) -> Double {
        switch Int.random(in: 0..<5, using: &random) {
        case 0: [0, 1, -0.0, .infinity, -.infinity, .ulpOfOne, 1 + .ulpOfOne, -.leastNonzeroMagnitude,
                 .greatestFiniteMagnitude, -.greatestFiniteMagnitude, .nan].randomElement(using: &random)!
        case 1: Double.random(in: 0...1, using: &random)
        case 2: Double.random(in: -1e6...0, using: &random)
        case 3: Double.random(in: 1...1e6, using: &random)
        default: Double.random(in: -2...2, using: &random)
        }
    }

    @Test("any value lands on the track, one already on it stays where it is, NaN lands at the start, and two values never swap order")
    func clampsOntoTheTrack() {
        var random = SeededGenerator(seed: 0x0F_1A_C7)
        for _ in 0..<Self.cases {
            let a = Self.value(&random)
            let b = Self.value(&random)
            #expect((0...1).contains(a.unitClamped), "\(a)")
            if (0...1).contains(a) { #expect(a.unitClamped == a, "\(a)") }
            if a.isNaN { #expect(a.unitClamped == 0) }
            if a <= b { #expect(a.unitClamped <= b.unitClamped, "\(a), \(b)") }
        }
    }
}
