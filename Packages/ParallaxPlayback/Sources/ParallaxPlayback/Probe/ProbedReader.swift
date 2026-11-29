import Foundation
import ParallaxCore
import Synchronization

/// A file's reader that keeps what the probe read of it. The demuxer or AVPlayer reads the same
/// bytes next, the file's first block and an MP4's `moov`, and is given them from here, not
/// from the share again.
final class ProbedReader: RandomAccessReading {
    /// A film's `moov` is a few megabytes. A read that would take what is kept past this is
    /// not kept.
    static let mostKept = 8 << 20

    private struct Kept {
        var isKeeping = true
        var stretches: [(offset: UInt64, data: Data)] = []
        var bytes = 0
        var fileSize: UInt64?
    }

    private let reader: any RandomAccessReading
    private let kept = Mutex(Kept())

    init(_ reader: any RandomAccessReading) {
        self.reader = reader
    }

    /// What is read from now on is not kept: the probe is over.
    func stopKeeping() {
        kept.withLock { $0.isKeeping = false }
    }

    var fileSize: UInt64 {
        get async throws {
            let size = try await reader.fileSize
            kept.withLock { $0.fileSize = size }
            return size
        }
    }

    func read(offset: UInt64, length: Int) async throws -> Data {
        let (held, atEnd) = kept.withLock { kept in
            let held = Self.bytes(at: offset, count: length, in: kept.stretches)
            return (held, kept.fileSize.map { offset + UInt64(held.count) >= $0 } ?? false)
        }
        if held.count == length || atEnd { return held }
        let after = offset + UInt64(held.count)
        if !held.isEmpty { return held + (try await read(offset: after, length: length - held.count)) }
        let data = try await reader.read(offset: offset, length: length)
        kept.withLock { kept in
            guard kept.isKeeping, !data.isEmpty, kept.bytes + data.count <= Self.mostKept else { return }
            kept.stretches.append((offset, data))
            kept.bytes += data.count
        }
        return data
    }

    /// Up to `count` bytes at `offset` out of the stretch that holds the most of them, empty
    /// when none holds `offset`.
    static func bytes(at offset: UInt64, count: Int, in stretches: [(offset: UInt64, data: Data)]) -> Data {
        stretches
            .filter { $0.offset <= offset && offset - $0.offset < UInt64($0.data.count) }
            .map { stretch in
                let start = stretch.data.startIndex + Int(offset - stretch.offset)
                return stretch.data.subdata(in: start..<min(start + count, stretch.data.endIndex))
            }
            .max { $0.count < $1.count } ?? Data()
    }
}
