import Foundation
import ParallaxCore
import Synchronization

/// The parts of one file read last, shared by every demuxer reading it.
///
/// A segment's audio is read where its video was, and AVPlayer asks for both at once, each from
/// a demuxer of its own. Without the shared blocks a file is fetched once per track as it plays.
///
/// libavformat calls back synchronously, on each demuxer's queue, so a read here blocks its
/// thread until the block is in. Two demuxers asking for one block share one fetch.
///
/// A read may say how far ahead of it to read, as one that goes on in order does. It is then
/// given 2 MB at its first request, and that many times 2 MB after are asked for while it works
/// through those. A read that says nothing looks for something and stops: it is given one block,
/// and more each time it reads on.
final class SessionBlockCache: @unchecked Sendable {
    static let blockSize = 1 << 18
    /// A segment and the one before it took 13 to 21 MB together in the 4K files measured.
    private static let blocksKept = (64 << 20) / blockSize
    /// 2 MB, what direct play asks for at a time.
    static let blocksPerRead = 8

    let size: Int64

    private let reader: any RandomAccessReading
    /// Guards everything below. A waiter releases it while it waits, so the fetch it waits for
    /// can publish.
    private let condition = NSCondition()
    private var kept: [Int64: (data: Data, used: Int)] = [:]
    private var keptBytes = 0
    private var fetchedBytes = 0
    private var uses = 0
    private var fetching: [Int64: Fetch] = [:]
    /// Blocks read ahead that no demuxer has taken yet, so none has counted them as fetched.
    private var uncounted: Set<Int64> = []

    /// One request to the reader, for one or more blocks. Its waiters take the blocks from it,
    /// not from `kept`, which may have dropped them by the time they wake. Read and written only
    /// with the lock held.
    private final class Fetch: @unchecked Sendable {
        var result: Result<[Int64: Data], any Error>?
    }

    init(reader: any RandomAccessReading, size: UInt64) {
        self.reader = reader
        self.size = Int64(clamping: size)
    }

    /// How many blocks a read for block `index` takes, `last` being the file's last block:
    /// `most`, or fewer up to the first one that `isPresent`, kept or on its way.
    static func blocksRead(for index: Int64, last: Int64, most: Int, isPresent: (Int64) -> Bool) -> Int64 {
        (1..<Int64(max(most, 1))).first { index + $0 > last || isPresent(index + $0) } ?? Int64(max(most, 1))
    }

    /// The most blocks a read for block `index` takes when it has not said it goes on in order:
    /// twice as many as are present in a row before it, one at least and `perRead` at most. A
    /// read at a new place so takes one block, and one that reads on from there more each time.
    static func mostBlocksRead(lookingFrom index: Int64, perRead: Int, isPresent: (Int64) -> Bool) -> Int {
        let before = (1...Int64(max(perRead, 1))).prefix { isPresent(index - $0) }.count
        return min(max(perRead, 1), max(1, 2 * before))
    }

    /// The block a read ahead starts at as block `index` is taken, nil for none: the first one
    /// not present of the `within` after it.
    static func readAheadStart(after index: Int64, last: Int64, within: Int, isPresent: (Int64) -> Bool) -> Int64? {
        (0..<Int64(max(within, 0))).lazy.map { index + 1 + $0 }.first { $0 <= last && !isPresent($0) }
    }

    /// What the blocks kept hold now, and every byte fetched from the reader so far.
    var bytes: (kept: Int, fetched: Int) {
        condition.lock()
        defer { condition.unlock() }
        return (keptBytes, fetchedBytes)
    }

    private var lastBlock: Int64 { (size - 1) / Int64(Self.blockSize) }

    private func isPresent(_ index: Int64) -> Bool {
        kept[index] != nil || fetching[index] != nil
    }

    /// Block `index`, which is shorter than `blockSize` where the file ends or the reader
    /// answered short. `ahead` is how many reads' worth after it the caller comes to next. `fetched` grows by
    /// what this call asked the reader for itself, and by a block read ahead that it is the
    /// first to take. Blocks the calling thread, which must not be one of the cooperative pool's.
    func block(_ index: Int64, ahead: Int = 0, fetched: inout Int) -> Result<Data, any Error> {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let block = kept[index] {
                uses += 1
                kept[index] = (block.data, uses)
                if uncounted.remove(index) != nil { fetched += block.data.count }
                readAhead(of: index, reads: ahead)
                return .success(block.data)
            }
            let asked = fetching[index]
            let most = ahead > 0
                ? Self.blocksPerRead
                : Self.mostBlocksRead(lookingFrom: index, perRead: Self.blocksPerRead, isPresent: isPresent)
            let fetch = asked ?? start(
                at: index, count: Self.blocksRead(for: index, last: lastBlock, most: most, isPresent: isPresent))
            while fetch.result == nil { condition.wait() }
            switch fetch.result {
            case .failure(let error)?:
                return .failure(error)
            case .success(let blocks)?:
                if asked == nil { fetched += blocks.values.reduce(0) { $0 + $1.count } }
                if let data = blocks[index] {
                    if asked != nil, uncounted.remove(index) != nil { fetched += data.count }
                    // Only as a block is taken, never while one is waited for: a read that
                    // is dropped leaves behind no more than it said it would come to.
                    readAhead(of: index, reads: ahead)
                    return .success(data)
                }
                // The reader answered this call's own request with nothing: the file ends here.
                if asked == nil { return .success(Data()) }
            case nil:
                break
            }
            // The reader answered another call's request short of this block: it is asked for again.
        }
    }

    /// Asks for what is not present of the `reads` reads' worth after `index`, a read's worth
    /// to a request. Called with the lock held.
    private func readAhead(of index: Int64, reads: Int) {
        while let ahead = Self.readAheadStart(
            after: index, last: lastBlock, within: reads * Self.blocksPerRead, isPresent: isPresent) {
            let count = Self.blocksRead(for: ahead, last: lastBlock, most: Self.blocksPerRead, isPresent: isPresent)
            for block in ahead..<ahead + count { uncounted.insert(block) }
            _ = start(at: ahead, count: count)
        }
    }

    /// Sends one request for `count` blocks from `index`, and publishes its answer when it is in.
    /// Called with the lock held.
    private func start(at index: Int64, count: Int64) -> Fetch {
        let fetch = Fetch()
        for asked in index..<index + count { fetching[asked] = fetch }
        Task.detached(priority: .userInitiated) { [self, reader] in
            let result: Result<Data, any Error>
            do {
                result = .success(
                    try await reader.read(offset: UInt64(index * Int64(Self.blockSize)), length: Int(count) * Self.blockSize))
            } catch {
                result = .failure(error)
            }
            publish(result, of: fetch, at: index, count: count)
        }
        return fetch
    }

    private func publish(_ result: Result<Data, any Error>, of fetch: Fetch, at index: Int64, count: Int64) {
        let blocks = result.map { data in
            Dictionary(uniqueKeysWithValues: stride(from: 0, to: data.count, by: Self.blockSize).map { start in
                (index + Int64(start / Self.blockSize),
                 data.subdata(in: data.startIndex + start..<data.startIndex + min(start + Self.blockSize, data.count)))
            })
        }
        condition.lock()
        defer { condition.unlock() }
        fetch.result = blocks
        for asked in index..<index + count where fetching[asked] === fetch { fetching[asked] = nil }
        if case .success(let blocks) = blocks {
            fetchedBytes += blocks.values.reduce(0) { $0 + $1.count }
            // A block that came back short is kept only where the file ends: elsewhere the next
            // read asks for it again.
            for (read, data) in blocks
            where Int64(data.count) == min(Int64(Self.blockSize), size - read * Int64(Self.blockSize)) {
                uses += 1
                keptBytes += data.count - (kept[read]?.data.count ?? 0)
                kept[read] = (data, uses)
            }
            while kept.count > Self.blocksKept, let oldest = kept.min(by: { $0.value.used < $1.value.used }) {
                keptBytes -= oldest.value.data.count
                kept[oldest.key] = nil
            }
        }
        // A block read ahead that was dropped before a demuxer took it is counted by whoever
        // fetches it again.
        uncounted = uncounted.filter(isPresent)
        condition.broadcast()
    }

    /// Straight from the reader, kept nowhere. `fetched` grows by what it read. Blocks the
    /// calling thread.
    func uncached(at offset: Int64, length: Int, fetched: inout Int) -> Result<Data, any Error> {
        let result = uncached(at: offset, length: length)
        if case .success(let data) = result {
            fetched += data.count
            condition.lock()
            fetchedBytes += data.count
            condition.unlock()
        }
        return result
    }

    private func uncached(at offset: Int64, length: Int) -> Result<Data, any Error> {
        let answer = Mutex<Result<Data, any Error>>(.success(Data()))
        let answered = DispatchSemaphore(value: 0)
        Task.detached { [reader] in
            let result: Result<Data, any Error>
            do {
                result = .success(try await reader.read(offset: UInt64(offset), length: length))
            } catch {
                result = .failure(error)
            }
            answer.withLock { $0 = result }
            answered.signal()
        }
        answered.wait()
        return answer.withLock { $0 }
    }
}
