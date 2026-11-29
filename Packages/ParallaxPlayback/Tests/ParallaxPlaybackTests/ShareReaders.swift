import Foundation
import Synchronization
import ParallaxCore

/// Counts what is read of `data`.
final class CountingReader: RandomAccessReading {
    let data: Data
    private let count = Mutex((bytes: 0, requests: 0))
    var bytesRead: Int { count.withLock { $0.bytes } }
    var requests: Int { count.withLock { $0.requests } }

    init(_ data: Data) { self.data = data }

    var fileSize: UInt64 { get async throws { UInt64(data.count) } }

    func read(offset: UInt64, length: Int) async throws -> Data {
        let read = try await InMemoryRandomAccessReader(data: data).read(offset: offset, length: length)
        count.withLock { $0 = (bytes: $0.bytes + read.count, requests: $0.requests + 1) }
        return read
    }
}

/// Fails reads as a share does when its connection drops: the next one, or every one from now on.
final class FailingReader: RandomAccessReading {
    struct Dropped: Error {}
    private enum Failing { case none, next, every }
    let data: Data
    private let failing = Mutex(Failing.none)

    init(data: Data) { self.data = data }

    func failNextRead() { failing.withLock { $0 = .next } }

    func failEveryRead() { failing.withLock { $0 = .every } }

    var fileSize: UInt64 { get async throws { UInt64(data.count) } }

    func read(offset: UInt64, length: Int) async throws -> Data {
        let fails = failing.withLock { failing in
            defer { if failing == .next { failing = .none } }
            return failing != .none
        }
        if fails { throw Dropped() }
        return try await InMemoryRandomAccessReader(data: data).read(offset: offset, length: length)
    }
}
