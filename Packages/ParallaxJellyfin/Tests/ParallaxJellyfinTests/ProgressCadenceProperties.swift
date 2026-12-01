import ParallaxCoreTestSupport
@testable import ParallaxJellyfin
import Testing

/// Which progress beats reach the server, over generated plays. The cases in PlaybackCases pin
/// a few plays at the end; these hold the rule over every speed, pause and jump.
@Suite("Which progress beats are sent")
struct ProgressCadenceProperties {
    private static let ticksPerSecond = 10_000_000
    private static let beatInterval: Duration = .milliseconds(500)

    /// A play from the start at `rate` times real time, one beat every `every` half seconds.
    private static func play(rate: Double, beats: Int, every halves: Int = 1) -> [(ticks: Int, at: Duration)] {
        (1 ... beats).map { index in
            let at = beatInterval * (index * halves)
            return (Int(Double(index * halves) * 0.5 * rate * Double(ticksPerSecond)), at)
        }
    }

    private static func sent(_ beats: [(ticks: Int, at: Duration)], paused: [Bool]? = nil) -> [Duration] {
        var cadence = ProgressCadence.started(ticks: 0, isPaused: false, at: .zero)
        var sent: [Duration] = []
        for (index, beat) in beats.enumerated() {
            let (sends, next) = cadence.admitting(ticks: beat.ticks, isPaused: paused?[index] ?? false, at: beat.at)
            if sends { sent.append(beat.at) }
            cadence = next
        }
        return sent
    }

    /// Each beat strays up to 0.4 s from where the play would be, as AVPlayer's beats do; inside
    /// the slack, so no stray reads as a seek.
    @Test("A steady play at any offered speed and beat spacing, its beats a little off their time, sends its first beat, then one per ten seconds")
    func steadyPlay() {
        var random = SeededGenerator(seed: 1)
        for _ in 0 ..< 200 {
            let rate = [0.5, 0.75, 1, 1.25, 1.5, 2].randomElement(using: &random)!
            let halves = [1, 2, 4, 8].randomElement(using: &random)!
            let beats = Int.random(in: 1 ... 240 / halves, using: &random)
            let play = Self.play(rate: rate, beats: beats, every: halves).map { beat in
                (ticks: max(0, beat.ticks + Int.random(in: -4 ... 4, using: &random) * Self.ticksPerSecond / 10), at: beat.at)
            }

            let sent = Self.sent(play)

            let expected = play.map(\.at).reduce(into: [Duration]()) { sent, at in
                if let last = sent.last, at - last < .seconds(10) { return }
                sent.append(at)
            }
            #expect(sent == expected, "rate \(rate), a beat every \(halves) half seconds, \(beats) beats")
        }
    }

    /// Half the jumps land within a second past the furthest the play could reach at its fastest
    /// rate plus the slack, forward or back.
    @Test("A jump the play could not have made in the time is sent at once, and later beats keep the window")
    func jumps() {
        var random = SeededGenerator(seed: 2)
        for _ in 0 ..< 200 {
            let rate = [0.5, 1, 2].randomElement(using: &random)!
            let before = Int.random(in: 3 ... 18, using: &random)
            let played = Self.play(rate: rate, beats: before)
            let tenth = Self.ticksPerSecond / 10, playedTenths = played.last!.ticks / tenth
            let reach = Bool.random(using: &random) ? 10 : 30_000
            let tenths = Bool.random(using: &random) || playedTenths < 11
                ? Int.random(in: 21 ... 20 + reach, using: &random)
                : -Int.random(in: 11 ... min(10 + reach, playedTenths), using: &random)
            let landing = played.last!.ticks + tenths * tenth
            let jumpAt = played.last!.at + Self.beatInterval

            let sent = Self.sent(played + [(landing, jumpAt), (landing + Self.ticksPerSecond / 2, jumpAt + Self.beatInterval)])

            #expect(sent.contains(jumpAt), "a jump of \(tenths) tenths of a second after \(before) beats at \(rate)x")
            #expect(sent.contains(jumpAt + Self.beatInterval) == false)
        }
    }

    @Test("A pause or a resume is sent at once, and nothing else is sent while paused inside the window")
    func pauses() {
        var random = SeededGenerator(seed: 3)
        for _ in 0 ..< 200 {
            let pauseAt = Int.random(in: 2 ... 19, using: &random)
            let beats = Self.play(rate: 1, beats: pauseAt) + (1 ... 4).map { step in
                (Int(Double(pauseAt) * 0.5 * Double(Self.ticksPerSecond)), Self.beatInterval * (pauseAt + step))
            }
            let paused = Array(repeating: false, count: pauseAt - 1) + [true, true, true, true, false]

            let sent = Self.sent(beats, paused: paused)

            #expect(sent.contains(Self.beatInterval * pauseAt))
            #expect(sent.contains(Self.beatInterval * (pauseAt + 4)))
            let between = sent.filter { $0 > Self.beatInterval * pauseAt && $0 < Self.beatInterval * (pauseAt + 4) }
            #expect(between.isEmpty)
        }
    }
}
