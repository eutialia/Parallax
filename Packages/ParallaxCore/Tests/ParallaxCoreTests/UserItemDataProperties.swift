import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

@Suite("How far through an item the user is, and what a server's answer changes")
struct UserItemDataProperties {
    private static let runs = 400

    /// Runtimes in ticks as a server sends them: missing, zero, negative, one tick, and real lengths.
    private static func runtimeTicks(_ random: inout SeededGenerator) -> Int64? {
        switch Int.random(in: 0..<6, using: &random) {
        case 0: nil
        case 1: 0
        case 2: -Int64.random(in: 1...LibraryFixtures.ticks(minutes: 90), using: &random)
        case 3: 1
        default: Int64.random(in: 2...LibraryFixtures.ticks(minutes: 600), using: &random)
        }
    }

    @Test("the fraction is the position over a positive runtime, and there is none without one")
    func fractionFromTicks() throws {
        var random = SeededGenerator(seed: 0xF7AC)
        for _ in 0..<Self.runs {
            let runtime = Self.runtimeTicks(&random)
            let position = Gen.position(against: runtime.map { .nanoseconds(max($0, 0) * 100) }, &random)
            let fraction = Gen.userData(position: position, &random).playedFraction(runtimeTicks: runtime)
            guard let runtime, runtime > 0 else {
                #expect(fraction == nil, "runtime \(String(describing: runtime))")
                continue
            }
            let value = try #require(fraction)
            #expect(abs(value * Double(runtime) - Double(position)) <= 1e-9 * Double(max(runtime, position)),
                    "\(position) of \(runtime) gave \(value)")
        }
    }

    /// An SMB file's duration is fractional, 5399.96 s say; a position at its end must read as
    /// the end, not past it.
    @Test("a Duration runtime counts every tick of it, so a position inside the runtime never reads past the end")
    func fractionFromDuration() {
        var random = SeededGenerator(seed: 0xD0BA)
        for _ in 0..<Self.runs {
            let runtime = Gen.runtime(&random)
            let data = Gen.userData(position: Gen.position(against: runtime, &random), &random)
            let fraction = data.playedFraction(runtime: runtime)
            guard data.playbackPositionTicks > 0, let runtime, runtime > .zero else {
                #expect(fraction == nil, "\(data.playbackPositionTicks) of \(String(describing: runtime))")
                continue
            }
            let ticks = Gen.ticks(runtime)
            #expect(fraction == data.playedFraction(runtimeTicks: ticks), "\(data.playbackPositionTicks) of \(runtime)")
            if data.playbackPositionTicks <= ticks {
                #expect(fraction.map { $0 <= 1 } == true, "\(data.playbackPositionTicks) of \(runtime) gave \(String(describing: fraction))")
            }
        }
    }

    /// Jellyfin sends a runtime as Int64 ticks; the largest of them is a Duration whose tick count
    /// rounds past what an Int64 holds.
    @Test("the longest runtime a server can send gives a fraction for any position, never a crash")
    func fractionFromTheLongestRuntime() {
        let longest = Duration.microseconds(Int64.max / 10)
        var random = SeededGenerator(seed: 0x10F6)
        for _ in 0..<Self.runs {
            let position = Int64.random(in: 1...Int64.max, using: &random)
            let fraction = LibraryFixtures.userData(positionTicks: position).playedFraction(runtime: longest)
            #expect(fraction.map { $0 > 0 && $0 <= 1 } == true, "\(position) gave \(String(describing: fraction))")
        }
    }

    /// With 61 seconds left the caption reads "2 min left", never "1 min left" followed by a
    /// minute of silence. Runtime and position count in whole seconds.
    @Test("the minutes left round up, and there are none once the position reaches the runtime")
    func remainingMinutes() throws {
        var random = SeededGenerator(seed: 0x4E3A)
        for _ in 0..<Self.runs {
            let runtime = Gen.runtime(&random)
            let data = Gen.userData(position: Gen.position(against: runtime, &random), &random)
            let minutes = data.remainingMinutes(runtime: runtime)
            let left = (runtime?.components.seconds ?? 0) - data.playbackPositionTicks / LibraryFixtures.ticksPerSecond
            guard let runtime, runtime.components.seconds > 0, left > 0 else {
                #expect(minutes == nil, "\(data.playbackPositionTicks) of \(String(describing: runtime))")
                continue
            }
            let value = try #require(minutes)
            #expect(Int64(value) * 60 >= left && Int64(value - 1) * 60 < left, "\(left) s left read \(value) min")
        }
    }

    @Test("favoriting changes the favorite flag and nothing else")
    func favoriteChangesOnlyTheFlag() {
        var random = SeededGenerator(seed: 0xFA5)
        for _ in 0..<Self.runs {
            let data = Gen.userData(&random)
            let flag = Bool.random(using: &random)
            #expect(data.withFavorite(flag).isFavorite == flag)
            #expect(data.withFavorite(flag).withFavorite(data.isFavorite) == data)
        }
    }

    /// A played-operation response's `isFavorite` is an absent field mapped to false, not real
    /// state. Its last-played date is real: Continue Watching orders on it, and an unwatch clears it.
    @Test("a played answer replaces everything but the favorite flag")
    func playedAnswerKeepsTheFavorite() {
        var random = SeededGenerator(seed: 0x91A7)
        for _ in 0..<Self.runs {
            let local = Gen.userData(&random)
            let answer = Gen.userData(&random)
            #expect(local.withPlayed(from: answer) == answer.withFavorite(local.isFavorite))
        }
    }

    @Test("what is saved reads back the same")
    func codableRoundTrip() throws {
        var random = SeededGenerator(seed: 0xC0DE)
        for _ in 0..<100 {
            try assertCodableRoundTrip(Gen.userData(&random))
        }
    }
}
