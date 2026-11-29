import Foundation
import Testing
import ParallaxCoreTestSupport
import ParallaxCore
@testable import ParallaxPlayback

@Suite("SessionBlockCache", .timeLimit(.minutes(1)))
struct SessionBlockCacheTests {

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
            #expect(!taken.contains { asked.present.contains($0) }, "seed \(seed): \(asked) read \(count)")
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

    /// Holds every read until `open()`, and keeps what was asked.
    private actor GatedReader: RandomAccessReading {
        private let backing = InMemoryRandomAccessReader(data: Data(count: 16 << 20))
        private var isOpen = false
        private var held: [CheckedContinuation<Void, Never>] = []
        private var arrivalWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
        private(set) var asked: [(offset: UInt64, length: Int)] = []

        var fileSize: UInt64 { get async throws { try await backing.fileSize } }

        func read(offset: UInt64, length: Int) async throws -> Data {
            asked.append((offset, length))
            arrivalWaiters.filter { $0.count <= asked.count }.forEach { $0.continuation.resume() }
            arrivalWaiters.removeAll { $0.count <= asked.count }
            if !isOpen { await withCheckedContinuation { held.append($0) } }
            return try await backing.read(offset: offset, length: length)
        }

        /// Returns once `count` reads have arrived.
        func waitForReads(_ count: Int) async {
            if asked.count >= count { return }
            await withCheckedContinuation { arrivalWaiters.append((count, $0)) }
        }

        func open() {
            isOpen = true
            held.forEach { $0.resume() }
            held = []
        }
    }

    /// `block(index)` on a thread of its own, as a demuxer's queue calls it.
    private static func block(_ index: Int64, ahead: Int = 0, of cache: SessionBlockCache) async -> Result<Data, any Error> {
        await counted(index, ahead: ahead, of: cache).block
    }

    /// The block, and what taking it added to the bytes its caller is told it fetched.
    private static func counted(
        _ index: Int64, ahead: Int, of cache: SessionBlockCache
    ) async -> (block: Result<Data, any Error>, fetched: Int) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var fetched = 0
                let block = cache.block(index, ahead: ahead, fetched: &fetched)
                continuation.resume(returning: (block, fetched))
            }
        }
    }

    private static func requests(_ reader: GatedReader) async -> [[UInt64]] {
        let block = UInt64(SessionBlockCache.blockSize)
        return await reader.asked.map { [$0.offset / block, UInt64($0.length) / block] }
    }

    /// What these save is round trips to the share and bytes nobody uses, which a delivery's
    /// ends see only as time.
    @Test("a read that looks for something asks for one block where it starts, and each time it reads on for twice what it has read so far, up to 2 MB")
    func aLookingReadStartsSmallAndGrows() async throws {
        let reader = GatedReader()
        await reader.open()
        let cache = SessionBlockCache(reader: reader, size: 16 << 20)

        for index in Int64(0)..<23 { _ = try await Self.block(index, of: cache).get() }

        #expect(await Self.requests(reader) == [[0, 1], [1, 2], [3, 6], [9, 8], [17, 8]])
    }

    @Test("a read that goes on in order asks for 2 MB where it starts, and once it has its first block keeps as many times 2 MB after it asked for as it says", arguments: [1, 4])
    func aReadGoingOnIsReadAheadOf(ahead: Int) async throws {
        let reader = GatedReader()
        let cache = SessionBlockCache(reader: reader, size: 16 << 20)
        let perRead = UInt64(SessionBlockCache.blocksPerRead)
        let aheadOfFirst = (1...UInt64(ahead)).map { [$0 * perRead, perRead] }

        async let first = Self.block(0, ahead: ahead, of: cache)
        await reader.waitForReads(1)
        let whileWaiting = await Self.requests(reader)
        await reader.open()
        _ = try await first.get()
        await reader.waitForReads(1 + ahead)
        for index in Int64(1)..<Int64(perRead) { _ = try await Self.block(index, ahead: ahead, of: cache).get() }
        let throughFirstRead = await Self.requests(reader)
        _ = try await Self.block(Int64(perRead), ahead: ahead, of: cache).get()
        await reader.waitForReads(2 + ahead)

        #expect(whileWaiting == [[0, perRead]])
        #expect(throughFirstRead.first == [0, perRead])
        #expect(throughFirstRead.dropFirst().sorted { $0[0] < $1[0] } == aheadOfFirst)
        #expect(await Self.requests(reader).last == [UInt64(ahead + 1) * perRead, perRead])
    }

    /// The first read's eight blocks are its caller's as they arrive. One read ahead is the
    /// caller's that first takes it, whether it is still on its way or already kept.
    @Test("a read that goes on in order is told of each byte fetched for it once, as it takes the block the byte is in")
    func bytesReadAheadAreCountedAsTheyAreTaken() async throws {
        let reader = GatedReader()
        let cache = SessionBlockCache(reader: reader, size: 16 << 20)
        let perRead = Int64(SessionBlockCache.blocksPerRead)

        async let first = Self.counted(0, ahead: 1, of: cache)
        await reader.waitForReads(1)
        await reader.open()
        let atStart = await first.fetched
        await reader.waitForReads(2)
        var after: [Int] = []
        for index in 1..<2 * perRead { after.append(await Self.counted(index, ahead: 1, of: cache).fetched) }

        #expect(atStart == Int(perRead) * SessionBlockCache.blockSize)
        #expect(after == (1..<2 * perRead).map { $0 < perRead ? 0 : SessionBlockCache.blockSize })
        #expect(cache.bytes.fetched >= atStart + after.reduce(0, +))
    }

    @Test("a block asked for while another read's request for it is on its way waits for that request")
    func blockOnItsWayIsNotAskedForAgain() async throws {
        let reader = GatedReader()
        let cache = SessionBlockCache(reader: reader, size: 16 << 20)

        async let first = Self.block(0, ahead: 1, of: cache)
        await reader.waitForReads(1)
        async let second = Self.block(3, of: cache)
        await reader.open()
        let blocks = try await (first.get(), second.get())

        #expect(blocks.0.count == SessionBlockCache.blockSize && blocks.1.count == SessionBlockCache.blockSize)
        #expect(await Self.requests(reader).first == [0, UInt64(SessionBlockCache.blocksPerRead)])
        #expect(await reader.asked.allSatisfy { $0.offset != 3 * UInt64(SessionBlockCache.blockSize) })
    }
}
