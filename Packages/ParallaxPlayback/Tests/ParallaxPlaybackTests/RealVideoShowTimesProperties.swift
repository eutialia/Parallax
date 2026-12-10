import Testing
import ParallaxCoreTestSupport
@testable import ParallaxPlayback

/// When RealVideo 3 and 4 pictures show, over streams laid out as RealMedia stores them: each
/// picture others are built on, then the B-pictures that show before it, each stamped a
/// millisecond after the packet before it. The streams start anywhere in an hour and run past
/// 8.192 s, where the 13 bits a picture's header holds start again.
@Suite("RealVideo show times")
struct RealVideoShowTimesProperties {
    private struct Picture {
        let shows: Int64
        let isBPicture: Bool
        let stamped: Int64
    }

    /// A stream in the order it is stored, from a keyframe.
    private static func stream(using random: inout SeededGenerator) -> [Picture] {
        var shows = Int64.random(in: 0...3_600_000, using: &random)
        var stored = [Picture(shows: shows, isBPicture: false, stamped: shows)]
        for _ in 0..<Int.random(in: 60...240, using: &random) {
            let between = (0..<Int.random(in: 0...3, using: &random)).map { _ in Int64.random(in: 1...200, using: &random) }
            let reference = shows + between.reduce(0, +) + .random(in: 1...200, using: &random)
            stored.append(Picture(shows: reference, isBPicture: false, stamped: reference))
            for step in between {
                shows += step
                stored.append(Picture(shows: shows, isBPicture: true, stamped: stored[stored.count - 1].stamped + 1))
            }
            shows = reference
        }
        return stored
    }

    /// The packet libavformat hands over: one slice, whose first four bytes hold the picture's
    /// kind and the low 13 bits of its time, among bits that are other things.
    private static func packet(_ picture: Picture, _ version: RealVideoShowTimes.Version, using random: inout SeededGenerator) -> [UInt8] {
        let (kindShift, timeShift) = version == .three ? (27, 7) : (29, 6)
        let kind: UInt32 = picture.isBPicture ? 3 : .random(in: 0...2, using: &random)
        let others = UInt32.random(in: 0...UInt32.max, using: &random) & ~(3 << kindShift | 0x1FFF << timeShift)
        let word = others | kind << kindShift | UInt32(picture.shows & 0x1FFF) << timeShift
        return [0] + [UInt8](repeating: 0, count: 8) + withUnsafeBytes(of: word.bigEndian, Array.init) + [0xAA, 0x55]
    }

    @Test("every picture is given the time it shows at, whatever its packet was stamped", arguments: [RealVideoShowTimes.Version.three, .four])
    func everyPictureShowsAtItsOwnTime(version: RealVideoShowTimes.Version) {
        var random = SeededGenerator(seed: 0x7276_3334)
        for run in 0..<200 {
            let stored = Self.stream(using: &random)
            var times = RealVideoShowTimes(version)
            let timed = stored.map { times.showTime(of: Self.packet($0, version, using: &random), stamped: $0.stamped) }
            #expect(timed == stored.map(\.shows), "run \(run)")
        }
    }

    @Test("a B-picture read before any picture it could be timed from has no time, and the pictures after it have theirs")
    func aBPictureWithNothingBeforeItHasNoTime() {
        var random = SeededGenerator(seed: 0x7276_3430)
        var times = RealVideoShowTimes(.four)
        let early = Picture(shows: 5000, isBPicture: true, stamped: 5101)
        let reference = Picture(shows: 5200, isBPicture: false, stamped: 5200)
        let late = Picture(shows: 5133, isBPicture: true, stamped: 5201)

        #expect(times.showTime(of: Self.packet(early, .four, using: &random), stamped: early.stamped) == nil)
        #expect(times.showTime(of: Self.packet(reference, .four, using: &random), stamped: reference.stamped) == 5200)
        #expect(times.showTime(of: Self.packet(late, .four, using: &random), stamped: late.stamped) == 5133)
    }

    @Test("a packet too short to hold a picture's header keeps the time it was stamped")
    func aShortPacketKeepsItsStamp() {
        var times = RealVideoShowTimes(.three)
        #expect(times.showTime(of: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0x60, 0], stamped: 41) == 41)
        #expect(times.showTime(of: [UInt8](), stamped: 41) == 41)
    }
}
