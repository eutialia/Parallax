import Testing
import ParallaxCoreTestSupport
@testable import ParallaxPlayback

/// How many blocks a read of the cache asks for, and where a read ahead starts.
@Suite("SessionBlockCache — properties")
struct SessionBlockCacheProperties {

    /// A file's blocks, some kept or on their way, and one asked for.
    private struct Asked: CustomStringConvertible {
        let index: Int64
        let last: Int64
        let perRead: Int
        let present: Set<Int64>

        /// Half the time the blocks before the one asked for are present in a run, as they are
        /// for a read that goes on in order.
        static func random(using generator: inout SeededGenerator) -> Asked {
            let last = Int64.random(in: 0...40, using: &generator)
            let index = Int64.random(in: 0...last, using: &generator)
            let density = Double.random(in: 0...1, using: &generator)
            let run = Bool.random(using: &generator) ? Int64.random(in: 0...14, using: &generator) : 0
            let present = Set((0...last).filter {
                $0 != index && (index - run..<index ~= $0 || Double.random(in: 0...1, using: &generator) < density)
            })
            return Asked(index: index, last: last, perRead: Int.random(in: 1...12, using: &generator), present: present)
        }

        /// How many blocks in a row before the one asked for are present.
        var runBefore: Int { (1...index + 1).prefix { present.contains(index - $0) }.count }

        var description: String { "block \(index) of 0...\(last), \(perRead) a read, present \(present.sorted())" }
    }

    private static let cases = 400

    @Test("a read takes the block asked for and the blocks after it up to the first one kept or on its way, the file's end, or the most it may take")
    func aReadTakesTheBlocksAfterUpToOnePresent() {
        let seed = UInt64(0x626C_6F63_6B73)
        var generator = SeededGenerator(seed: seed)
        for _ in 0..<Self.cases {
            let asked = Asked.random(using: &generator)
            let count = SessionBlockCache.blocksRead(
                for: asked.index, last: asked.last, most: asked.perRead, isPresent: asked.present.contains)
            let taken = asked.index..<asked.index + count
            let following = asked.index + count

            #expect(count >= 1 && count <= Int64(asked.perRead), "seed \(seed): \(asked) read \(count)")
            #expect(taken.upperBound - 1 <= asked.last, "seed \(seed): \(asked) read \(count)")
            #expect(taken.contains { asked.present.contains($0) } == false, "seed \(seed): \(asked) read \(count)")
            #expect(
                count == Int64(asked.perRead) || following > asked.last || asked.present.contains(following),
                "seed \(seed): \(asked) read \(count)")
        }
    }

    @Test("a read that looks for something may take one block at a new place, and twice the blocks present in a row before it up to a read's worth")
    func aLookingReadGrowsWithTheRunBeforeIt() {
        let seed = UInt64(0x6C6F_6F6B)
        var generator = SeededGenerator(seed: seed)
        for _ in 0..<Self.cases {
            let asked = Asked.random(using: &generator)
            let most = SessionBlockCache.mostBlocksRead(
                lookingFrom: asked.index, perRead: asked.perRead, isPresent: asked.present.contains)

            #expect(most >= 1 && most <= asked.perRead, "seed \(seed): \(asked) may read \(most)")
            #expect(most <= max(1, 2 * asked.runBefore), "seed \(seed): \(asked) may read \(most)")
            #expect(
                most == asked.perRead || most == max(1, 2 * asked.runBefore),
                "seed \(seed): \(asked) may read \(most)")
        }
    }

    @Test("a read ahead starts at the first block not kept or on its way of those it looks at after the one taken, and there is none when all of them are or the file ends first")
    func aReadAheadStartsAtTheFirstBlockMissing() {
        let seed = UInt64(0x6168_6561_64)
        var generator = SeededGenerator(seed: seed)
        for _ in 0..<Self.cases {
            let asked = Asked.random(using: &generator)
            let start = SessionBlockCache.readAheadStart(
                after: asked.index, last: asked.last, within: asked.perRead, isPresent: asked.present.contains)
            let ahead = (asked.index + 1...asked.index + Int64(asked.perRead)).filter { $0 <= asked.last }
            let missing = ahead.filter { !asked.present.contains($0) }

            #expect(start == missing.first, "seed \(seed): \(asked) reads ahead from \(String(describing: start))")
        }
    }
}
