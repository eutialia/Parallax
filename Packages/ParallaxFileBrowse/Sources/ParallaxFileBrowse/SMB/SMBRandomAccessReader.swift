import Foundation
import ParallaxCore

/// One file on an SMB share.
///
/// The reader borrows one connection from the pool on its first request, opens the file once and
/// keeps it open until `close`. Requests started together are on the wire together, up to
/// `maxOverlappingReads`.
actor SMBRandomAccessReader: RemoteFile {
    /// The most that was measured: opening a 20 GB file took 6.6 s with one read at a time and
    /// 1.5 s with the file kept open and reads overlapping.
    static let maxOverlappingReads = 8

    private struct Opened {
        let borrowed: SMBConnectionPool.Borrowed
        let file: SMBOpenFile
    }

    private enum Access {
        case unopened
        /// Requests that arrive while the first one is still opening the file wait for the same open.
        case opening(Task<Opened, any Error>)
        case open(Opened)
        /// After `close`, for good: a late read must not borrow a connection nothing returns.
        case closed
    }

    private let pool: SMBConnectionPool
    private let target: SMBConnectionTarget
    private let path: String
    private var access = Access.unopened
    private var cachedFileSize: UInt64?
    private var transportFaulted = false
    private var unreusable = false
    private var readsOnWire = 0
    private var readsQueued: [CheckedContinuation<Void, Never>] = []

    init(pool: SMBConnectionPool, target: SMBConnectionTarget, path: String) {
        self.pool = pool
        self.target = target
        self.path = path
    }

    var hadTransportFault: Bool { transportFaulted }

    /// Asked of the server once. A file that grows afterwards keeps the size its first reader saw,
    /// so a `Content-Range` already sent stays true.
    var fileSize: UInt64 {
        get async throws {
            if let cachedFileSize { return cachedFileSize }
            let opened = try await openedFile()
            do {
                let size = try await opened.borrowed.connection.size(of: opened.file)
                cachedFileSize = size
                return size
            } catch {
                note(error)
                throw error
            }
        }
    }

    /// Up to `length` bytes at `offset`. A read that crosses the end returns what is left, and one
    /// past the end returns nothing. A read longer than one request is sent as several at once,
    /// each taking a slot of its own. Once the file's size is known, nothing past it is asked for.
    func read(offset: UInt64, length: Int) async throws -> Data {
        let wanted = cachedFileSize.map { offset < $0 ? Int(clamping: min(UInt64(length), $0 - offset)) : 0 } ?? length
        guard wanted > 0 else { return Data() }
        let opened = try await openedFile()
        let requests = Self.requests(for: wanted, at: offset)
        let answers = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask { (index, try await self.request(opened, at: request.offset, length: request.length)) }
            }
            var answers: [Int: Data] = [:]
            for try await (index, answer) in group { answers[index] = answer }
            return answers
        }
        // The server shortens a request it has no credits for, so a short answer is not yet the
        // end of the file. Only what it left out is asked for again; the answers after it stay.
        var joined = Data(capacity: wanted)
        for (index, request) in requests.enumerated() {
            let missing = try await bytes(opened, from: offset + UInt64(joined.count), to: request.offset)
            joined.append(missing.data)
            if missing.endsFile { return joined }
            joined.append(answers[index] ?? Data())
        }
        let (end, overflow) = offset.addingReportingOverflow(UInt64(wanted))
        joined.append(try await bytes(opened, from: offset + UInt64(joined.count), to: overflow ? .max : end).data)
        return joined
    }

    /// The bytes from `start` up to `end`, one request at a time. `endsFile` when a request came
    /// back empty: the file ends there.
    private func bytes(_ opened: Opened, from start: UInt64, to end: UInt64) async throws -> (data: Data, endsFile: Bool) {
        var data = Data()
        while start + UInt64(data.count) < end {
            let position = start + UInt64(data.count)
            let more = try await request(
                opened, at: position, length: Int(clamping: min(end - position, UInt64(SMBConnection.readChunk))))
            guard !more.isEmpty else { return (data, true) }
            data.append(more)
        }
        return (data, false)
    }

    /// The requests a read of `length` bytes at `offset` is sent as: `SMBConnection.readChunk`
    /// each, the last one shorter. None starts past the last offset there is.
    static func requests(for length: Int, at offset: UInt64) -> [(offset: UInt64, length: Int)] {
        stride(from: 0, to: length, by: SMBConnection.readChunk).compactMap { start in
            let (position, overflow) = offset.addingReportingOverflow(UInt64(start))
            return overflow ? nil : (position, min(SMBConnection.readChunk, length - start))
        }
    }

    private func request(_ opened: Opened, at offset: UInt64, length: Int) async throws -> Data {
        await takeReadSlot()
        defer { giveReadSlot() }
        try Task.checkCancellation()
        do {
            return try await opened.borrowed.connection.read(opened.file, offset: offset, length: length)
        } catch {
            note(error)
            throw error
        }
    }

    func markUnreusable() {
        unreusable = true
    }

    func close() async {
        guard case .open(let opened) = access else {
            access = .closed
            return
        }
        access = .closed
        opened.borrowed.connection.release(opened.file)
        if unreusable { opened.borrowed.connection.close() }
        await pool.checkin(opened.borrowed)
    }

    // MARK: - Opening

    private func openedFile() async throws -> Opened {
        switch access {
        case .closed:
            throw CancellationError()
        case .open(let opened):
            return opened
        case .opening(let opening):
            return try await opened(by: opening)
        case .unopened:
            let opening = Task { try await self.open() }
            access = .opening(opening)
            return try await opened(by: opening)
        }
    }

    /// A waiter resumes after the open published itself, and a `close` can run in between.
    private func opened(by opening: Task<Opened, any Error>) async throws -> Opened {
        let opened = try await opening.value
        guard case .open = access else { throw CancellationError() }
        return opened
    }

    private func open() async throws -> Opened {
        let borrowed: SMBConnectionPool.Borrowed
        let file: SMBOpenFile
        do {
            borrowed = try await pool.checkout(target)
            do {
                file = try await borrowed.connection.open(path)
            } catch {
                await pool.checkin(borrowed)
                throw error
            }
        } catch {
            note(error)
            if case .opening = access { access = .unopened }
            throw error
        }
        guard case .opening = access else {
            // `close` ran while the file was opening and had nothing to give back.
            borrowed.connection.release(file)
            await pool.checkin(borrowed)
            throw CancellationError()
        }
        let opened = Opened(borrowed: borrowed, file: file)
        access = .open(opened)
        return opened
    }

    private func note(_ error: any Error) {
        if let failure = error as? FileShareError, failure.isTransport { transportFaulted = true }
    }

    // MARK: - Overlap

    private func takeReadSlot() async {
        guard readsOnWire >= Self.maxOverlappingReads else {
            readsOnWire += 1
            return
        }
        await withCheckedContinuation { readsQueued.append($0) }
    }

    /// Hands the slot to the longest-waiting read, or frees it.
    private func giveReadSlot() {
        guard !readsQueued.isEmpty else {
            readsOnWire -= 1
            return
        }
        readsQueued.removeFirst().resume()
    }
}
