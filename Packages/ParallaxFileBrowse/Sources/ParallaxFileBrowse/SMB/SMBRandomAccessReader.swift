import Foundation
import ParallaxCore

/// What a file's owner needs from its reader beyond the reads.
public protocol SMBShareReading: RandomAccessReading {
    /// Whether any request of this reader failed because the link did: the socket died, the
    /// sign-in could not connect, or a reply did not come. A caller uses it to not blame the file.
    var hadTransportFault: Bool { get async }
    /// Ends the reader. Reads still waiting fail as cancelled at once, and the connection goes
    /// back to the pool without waiting for the server.
    func disconnect() async
    /// Makes `disconnect` close the connection instead of returning it. For a connection held so
    /// long, by a playback of hours, that it may have degraded without a read ever failing.
    func markUnreusable() async
}

/// One file on a share, read at any offset: for the container probe, a sidecar image, and the
/// local server that feeds AVPlayer.
///
/// The reader borrows one connection from the pool on its first request, opens the file once and
/// keeps it open until `disconnect`. Reads started together are on the wire together, up to
/// `maxOverlappingReads`.
actor SMBRandomAccessReader: SMBShareReading {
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
        /// After `disconnect`, for good: a late read must not borrow a connection nothing returns.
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
    /// past the end returns nothing.
    func read(offset: UInt64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        let opened = try await openedFile()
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

    func disconnect() async {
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

    /// A waiter resumes after the open published itself, and a `disconnect` can run in between.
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
            // `disconnect` ran while the file was opening and had nothing to give back.
            borrowed.connection.release(file)
            await pool.checkin(borrowed)
            throw CancellationError()
        }
        let opened = Opened(borrowed: borrowed, file: file)
        access = .open(opened)
        return opened
    }

    private func note(_ error: any Error) {
        if let failure = error as? SMBError, failure.isTransport { transportFaulted = true }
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
