import Foundation
import os
import SMB2
import SMB2.Raw

/// One signed-in connection to a share.
///
/// A libsmb2 context is not thread-safe, so one thread owns this one: it runs the socket loop,
/// starts every request, receives every reply and destroys the context. Every other thread only
/// adds work to that thread's queue, which is why closing a connection can never race a call on it.
///
/// Requests overlap: each resumes its caller when its own reply arrives. A caller that stops
/// waiting leaves its request on the wire, and the reply is dropped when it comes. A request with
/// no reply at its deadline closes the connection, which fails every other request on it.
final class SMBConnection: Sendable {
    /// How long any request, the sign-in included, may go without its reply.
    static let requestDeadline: Duration = .seconds(20)

    /// The largest read sent as one request. A read costs one credit per 64 KiB and the server
    /// grants a few hundred per connection, so eight overlapping reads of this size stay inside
    /// the grant. libsmb2 shortens a read it has no credits for, down to nothing.
    static let readChunk = 1 << 20

    private let channel: SMBChannel
    private let clock: any Clock<Duration>

    private init(clock: any Clock<Duration>) throws(SMBError) {
        guard let context = smb2_init_context() else { throw .connectionLost }
        var descriptors: [Int32] = [0, 0]
        guard pipe(&descriptors) == 0 else {
            smb2_destroy_context(context)
            throw .connectionLost
        }
        for descriptor in descriptors {
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        }
        self.clock = clock
        channel = SMBChannel(wake: descriptors[1])
        let loop = SMBLoop(context: context, wake: descriptors[0], channel: channel)
        Thread.detachNewThread { loop.run() }
    }

    deinit {
        channel.shutDown(.connectionLost)
    }

    /// Signs in to `target`'s share. The host name is resolved here and libsmb2 is given the
    /// address: its own lookup blocks the thread and no deadline reaches it. One deadline covers
    /// the lookup and the sign-in.
    static func connect(to target: SMBConnectionTarget, clock: any Clock<Duration>) async throws -> SMBConnection {
        let deadline = SMBDeadline(after: requestDeadline, on: clock)
        let addresses = try await SMBHost.addresses(of: target.host, before: deadline)
        var failure: any Error = SMBError.connectionLost
        for address in addresses {
            let connection = try SMBConnection(clock: clock)
            do {
                try await connection.signIn(to: address, target: target, deadline: deadline)
                return connection
            } catch SMBError.connectionLost {
                connection.close()
                failure = SMBError.connectionLost
            } catch {
                connection.close()
                throw error
            }
        }
        throw failure
    }

    /// False once the socket died, a deadline passed, or `close()` ran.
    var isOpen: Bool { channel.closing == nil }

    /// Closes the socket. Requests still on the wire fail, and nothing waits for the server.
    func close() {
        channel.shutDown(.connectionLost)
    }

    private func signIn(to address: String, target: SMBConnectionTarget, deadline: SMBDeadline) async throws {
        try await request(deadline: deadline) { context, box in
            smb2_set_user(context, target.username)
            smb2_set_password(context, target.password)
            if !target.domain.isEmpty { smb2_set_domain(context, target.domain) }
            return smb2_connect_share_async(context, address, target.share, target.username, smbReplyArrived, box)
        } finish: { _, _ in () }
    }

    /// One folder level. `path` is share-relative; empty is the share's root.
    func list(_ path: String) async throws -> [SMBDirectoryEntry] {
        let path = Self.shareRelative(path)
        return try await request { context, box in
            smb2_opendir_async(context, path, smbReplyArrived, box)
        } finish: { context, data in
            guard let data else { return [] }
            let directory = data.assumingMemoryBound(to: smb2dir.self)
            defer { smb2_closedir(context, directory) }
            var entries: [SMBDirectoryEntry] = []
            while let entry = smb2_readdir(context, directory)?.pointee {
                let name = String(cString: entry.name)
                guard name != ".", name != ".." else { continue }
                entries.append(SMBDirectoryEntry(
                    name: name,
                    isDirectory: entry.st.smb2_type == UInt32(SMB2_TYPE_DIRECTORY),
                    size: Int64(clamping: entry.st.smb2_size),
                    modifiedAt: Self.date(seconds: entry.st.smb2_mtime, nanoseconds: entry.st.smb2_mtime_nsec),
                    createdAt: Self.date(seconds: entry.st.smb2_btime, nanoseconds: entry.st.smb2_btime_nsec)
                ))
            }
            return entries
        }
    }

    /// The server's disk shares, without those whose names end in `$`. Only a connection signed in
    /// to `IPC$` can ask.
    func shares() async throws -> [SMBShare] {
        try await request { context, box in
            smb2_share_enum_async(context, SMB2_SHARE_INFO_1, smbReplyArrived, box)
        } finish: { context, data in
            guard let data else { return [] }
            defer { smb2_free_data(context, data) }
            let reply = data.assumingMemoryBound(to: smb2_share_enum_reply.self).pointee
            guard let listed = reply.share_info.info_1 else { return [] }
            return UnsafeBufferPointer(start: listed, count: Int(reply.entries_read)).compactMap { share in
                let name = String(cString: share.netname)
                let isDisk = share.type & 0x0FFF_FFFF == UInt32(SMB2_SHARE_TYPE_DISKTREE)
                guard isDisk, !name.hasSuffix("$") else { return nil }
                return SMBShare(name: name, comment: share.remark.map { String(cString: $0) } ?? "")
            }
        }
    }

    /// Opens `path` for reading. The file stays open on the server until `release`.
    func open(_ path: String) async throws -> SMBOpenFile {
        let path = Self.shareRelative(path)
        return try await request { context, box in
            smb2_open_async(context, path, O_RDONLY, smbReplyArrived, box)
        } finish: { _, data in
            SMBOpenFile(handle: data.map { OpaquePointer($0) })
        } unclaimed: { [channel] context, file in
            file.isReleased = true
            SMBLoop.closeIfQuiet(file, context: context, channel: channel)
        }
    }

    func size(of file: SMBOpenFile) async throws -> UInt64 {
        let stat = SMBAllocation(byteCount: MemoryLayout<smb2_stat_64>.size)
        return try await request(using: file) { context, handle, box in
            smb2_fstat_async(context, handle, stat.bytes?.assumingMemoryBound(to: smb2_stat_64.self), smbReplyArrived, box)
        } finish: { _, _ in
            stat.bytes?.assumingMemoryBound(to: smb2_stat_64.self).pointee.smb2_size ?? 0
        }
    }

    /// Up to `length` bytes at `offset`, and fewer only at the end of the file. Reads of one file
    /// may overlap.
    func read(_ file: SMBOpenFile, offset: UInt64, length: Int) async throws -> Data {
        var collected = Data()
        while collected.count < length {
            let position = offset.addingReportingOverflow(UInt64(collected.count))
            guard !position.overflow else { break }
            let chunk = try await readOnce(file, offset: position.partialValue, length: min(length - collected.count, Self.readChunk))
            guard !chunk.isEmpty else { break }
            if collected.isEmpty { collected = chunk } else { collected.append(chunk) }
        }
        return collected
    }

    private func readOnce(_ file: SMBOpenFile, offset: UInt64, length: Int) async throws -> Data {
        let buffer = SMBAllocation(byteCount: length)
        return try await request(using: file) { context, handle, box in
            smb2_pread_async(
                context, handle, buffer.bytes?.assumingMemoryBound(to: UInt8.self), UInt32(length), offset,
                smbReplyArrived, box)
        } finish: { status, _ in
            buffer.takeData(count: Int(status))
        }
    }

    /// Ends the caller's use of `file`. Reads still waiting on it fail as cancelled at once, and
    /// the file is closed on the server once their replies are in. Nothing waits for that.
    func release(_ file: SMBOpenFile) {
        channel.submit(SMBWork(
            run: { [channel] context in
                file.isReleased = true
                for abandon in file.waiting.values { abandon() }
                file.waiting = [:]
                SMBLoop.closeIfQuiet(file, context: context, channel: channel)
            },
            reject: { _ in }
        ))
    }

    // MARK: - Requests

    /// Sends one request and waits for its reply.
    ///
    /// - Parameters:
    ///   - start: runs on the connection's thread and calls libsmb2's `_async` function with the
    ///     given callback data. A negative return means libsmb2 took nothing.
    ///   - finish: runs on the thread when the reply is a success, with libsmb2's status and
    ///     command data, and returns the value.
    ///   - unclaimed: runs on the thread with a value whose caller had already left.
    private func request<Value: Sendable>(
        deadline: SMBDeadline? = nil,
        start: @escaping (_ context: UnsafeMutablePointer<smb2_context>, _ box: UnsafeMutableRawPointer) -> Int32,
        finish: @escaping (_ context: UnsafeMutablePointer<smb2_context>, _ data: UnsafeMutableRawPointer?) -> Value,
        unclaimed: @escaping (_ context: UnsafeMutablePointer<smb2_context>, Value) -> Void = { _, _ in }
    ) async throws -> Value {
        let reply = SMBReply<Value>()
        let deadline = deadline ?? SMBDeadline(after: Self.requestDeadline, on: clock)
        channel.submit(SMBWork(
            run: { [channel] context in
                SMBLoop.send(
                    context: context, channel: channel, deadline: deadline,
                    start: { start(context, $0) },
                    succeeded: { _, data in
                        let value = finish(context, data)
                        if !reply.settle(.success(value)) { unclaimed(context, value) }
                    },
                    failed: { reply.settle(.failure($0)) })
            },
            reject: { reply.settle(.failure($0)) }
        ))
        return try await reply.value()
    }

    /// `request` for a call on an open file. The file is not closed on the server while the
    /// request is on the wire: libsmb2 writes to the handle when a read's reply arrives.
    private func request<Value: Sendable>(
        using file: SMBOpenFile,
        start: @escaping (_ context: UnsafeMutablePointer<smb2_context>, _ handle: OpaquePointer, _ box: UnsafeMutableRawPointer) -> Int32,
        finish: @escaping (_ status: Int32, _ data: UnsafeMutableRawPointer?) -> Value
    ) async throws -> Value {
        let reply = SMBReply<Value>()
        let deadline = SMBDeadline(after: Self.requestDeadline, on: clock)
        channel.submit(SMBWork(
            run: { [channel] context in
                guard let handle = file.handle, !file.isReleased else {
                    reply.settle(.failure(CancellationError()))
                    return
                }
                let ticket = file.nextTicket
                file.nextTicket += 1
                file.waiting[ticket] = { reply.settle(.failure(CancellationError())) }
                file.onWire += 1
                let landed: () -> Void = {
                    file.onWire -= 1
                    file.waiting[ticket] = nil
                    SMBLoop.closeIfQuiet(file, context: context, channel: channel)
                }
                SMBLoop.send(
                    context: context, channel: channel, deadline: deadline,
                    start: { start(context, handle, $0) },
                    succeeded: { status, data in
                        reply.settle(.success(finish(status, data)))
                        landed()
                    },
                    failed: {
                        reply.settle(.failure($0))
                        landed()
                    })
            },
            reject: { reply.settle(.failure($0)) }
        ))
        return try await reply.value()
    }

    private static func shareRelative(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// nil for a time the server left unset.
    private static func date(seconds: UInt64, nanoseconds: UInt64) -> Date? {
        guard seconds != 0 else { return nil }
        return Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1_000_000_000)
    }
}

/// A file open on a connection. Its state is read and written only on that connection's thread.
final class SMBOpenFile: @unchecked Sendable {
    /// libsmb2's handle, nil once the close was sent.
    fileprivate var handle: OpaquePointer?
    fileprivate var isReleased = false
    /// Requests on this file whose replies are not in yet.
    fileprivate var onWire = 0
    /// How to fail each caller still waiting on this file, by request.
    fileprivate var waiting: [Int: () -> Void] = [:]
    fileprivate var nextTicket = 0

    fileprivate init(handle: OpaquePointer?) {
        self.handle = handle
    }
}

// MARK: - The thread

/// The callback every request gives libsmb2. `box` is the request's `SMBRequest`, retained since
/// the request was sent.
private let smbReplyArrived: smb2_command_cb = { _, status, data, box in
    guard let box else { return }
    Unmanaged<SMBRequest>.fromOpaque(box).takeRetainedValue().replied(status, data)
}

/// What libsmb2 holds for one request until its reply arrives.
private final class SMBRequest {
    let replied: (_ status: Int32, _ data: UnsafeMutableRawPointer?) -> Void

    init(replied: @escaping (_ status: Int32, _ data: UnsafeMutableRawPointer?) -> Void) {
        self.replied = replied
    }
}

/// Work for a connection's thread: `run` there while the connection is open, or `reject` with the
/// reason it is not.
private struct SMBWork: @unchecked Sendable {
    let run: (_ context: UnsafeMutablePointer<smb2_context>) -> Void
    let reject: (SMBError) -> Void
}

/// The way into a connection's thread from any other.
private final class SMBChannel: Sendable {
    private struct State {
        var queue: [SMBWork] = []
        var closing: SMBError?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let wake: Int32

    init(wake: Int32) {
        self.wake = wake
    }

    /// Why the connection is closing, nil while it is open.
    var closing: SMBError? { state.withLock { $0.closing } }

    func submit(_ work: SMBWork) {
        let refused: SMBError? = state.withLock { state in
            if let closing = state.closing { return closing }
            state.queue.append(work)
            signal()
            return nil
        }
        if let refused { work.reject(refused) }
    }

    /// Tells the thread to close the socket and fail what is on the wire with `reason`. The first
    /// reason given is the one that counts.
    func shutDown(_ reason: SMBError) {
        state.withLock { state in
            guard state.closing == nil else { return }
            state.closing = reason
            signal()
        }
    }

    /// The work queued since the last call, and whether the connection is closing.
    func take() -> (work: [SMBWork], closing: SMBError?) {
        state.withLock { state in
            defer { state.queue = [] }
            return (state.queue, state.closing)
        }
    }

    /// Called with the lock held, and only while the connection is open: the thread closes the
    /// pipe after it has seen `closing`, so a later write could land in a reused descriptor.
    private func signal() {
        var byte: UInt8 = 1
        _ = write(wake, &byte, 1)
    }

    func closeWakeEnd() {
        Darwin.close(wake)
    }
}

/// The loop one connection's thread runs, and the only code that calls into its context.
private struct SMBLoop: @unchecked Sendable {
    let context: UnsafeMutablePointer<smb2_context>
    let wake: Int32
    let channel: SMBChannel

    func run() {
        var socket: Int32 = -1
        while true {
            let (work, closing) = channel.take()
            if let closing {
                for item in work { item.reject(closing) }
                break
            }
            for item in work { item.run(context) }

            let current = smb2_get_fd(context)
            if current >= 0, current != socket {
                socket = current
                // A write to a socket the peer already closed must fail, not raise SIGPIPE.
                var on: Int32 = 1
                setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            }
            var polled = [
                pollfd(fd: current, events: Int16(truncatingIfNeeded: smb2_which_events(context)), revents: 0),
                pollfd(fd: wake, events: Int16(POLLIN), revents: 0),
            ]
            guard poll(&polled, 2, -1) >= 0 else {
                if errno != EINTR { channel.shutDown(.connectionLost) }
                continue
            }
            if polled[1].revents != 0 {
                var drained = [UInt8](repeating: 0, count: 64)
                while read(wake, &drained, drained.count) > 0 {}
            }
            if polled[0].revents != 0, smb2_service(context, Int32(polled[0].revents)) < 0 {
                channel.shutDown(.connectionLost)
            }
        }
        // Completes every request still on the wire. Each fails with the reason in the channel.
        smb2_destroy_context(context)
        channel.closeWakeEnd()
        Darwin.close(wake)
    }

    /// Sends one request from the thread, with a timer that closes the connection if no reply
    /// arrives by `deadline`. The timer outlives a caller that stopped waiting.
    static func send(
        context: UnsafeMutablePointer<smb2_context>,
        channel: SMBChannel,
        deadline: SMBDeadline,
        start: (_ box: UnsafeMutableRawPointer) -> Int32,
        succeeded: @escaping (_ status: Int32, _ data: UnsafeMutableRawPointer?) -> Void,
        failed: @escaping (any Error) -> Void
    ) {
        let timer = Task {
            guard (try? await deadline.wait()) != nil else { return }
            channel.shutDown(.timedOut)
        }
        let request = SMBRequest { status, data in
            timer.cancel()
            if status >= 0 {
                succeeded(status, data)
            } else {
                failed(failure(status, context: context, channel: channel))
            }
        }
        let box = Unmanaged.passRetained(request)
        let accepted = start(box.toOpaque())
        if accepted < 0 {
            box.release()
            request.replied(accepted, nil)
        }
    }

    /// What a failed request's status means. A connection that is closing fails everything with
    /// its reason. Otherwise the server's NT status decides, read from the context and trusted only
    /// when it is the one this status came from. A failure with no such status leaves the
    /// connection in a state nobody knows, so it is closed.
    private static func failure(_ status: Int32, context: UnsafeMutablePointer<smb2_context>, channel: SMBChannel) -> SMBError {
        if let closing = channel.closing { return closing }
        let ntStatus = UInt32(bitPattern: smb2_get_nterror(context))
        if ntStatus != 0, -nterror_to_errno(ntStatus) == status {
            let failure = SMBError(ntStatus: ntStatus)
            if case .refused = failure { channel.shutDown(.connectionLost) }
            return failure
        }
        channel.shutDown(.connectionLost)
        return .connectionLost
    }

    /// Closes a released file on the server once nothing on the wire uses it. Nobody waits for
    /// the reply and it has no deadline: a server that stopped answering is found by the next
    /// request on the connection.
    static func closeIfQuiet(_ file: SMBOpenFile, context: UnsafeMutablePointer<smb2_context>, channel: SMBChannel) {
        guard file.isReleased, file.onWire == 0, let handle = file.handle else { return }
        file.handle = nil
        guard channel.closing == nil else { return }
        let request = SMBRequest { _, _ in }
        let box = Unmanaged.passRetained(request)
        if smb2_close_async(context, handle, smbReplyArrived, box.toOpaque()) < 0 {
            box.release()
        }
    }
}

// MARK: - Pieces

/// A point on the injected clock by which a reply must be in.
struct SMBDeadline: Sendable {
    /// Returns once the deadline has passed. Throws when the waiting task is cancelled first.
    let wait: @Sendable () async throws -> Void

    init(after duration: Duration, on clock: any Clock<Duration>) {
        wait = Self.waiter(after: duration, on: clock)
    }

    private static func waiter<C: Clock>(
        after duration: Duration, on clock: C
    ) -> @Sendable () async throws -> Void where C.Duration == Duration {
        let due = clock.now.advanced(by: duration)
        return { try await clock.sleep(until: due, tolerance: nil) }
    }
}

/// A value that arrives once, from another thread, for a waiter that may stop waiting first.
final class SMBReply<Value: Sendable>: Sendable {
    private struct State {
        var result: Result<Value, any Error>?
        var waiter: CheckedContinuation<Value, any Error>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Whether `result` became the reply. False when an earlier one did, or the waiter had left.
    @discardableResult
    func settle(_ result: Result<Value, any Error>) -> Bool {
        let (first, waiter): (Bool, CheckedContinuation<Value, any Error>?) = state.withLock { state in
            guard state.result == nil else { return (false, nil) }
            state.result = result
            defer { state.waiter = nil }
            return (true, state.waiter)
        }
        waiter?.resume(with: result)
        return first
    }

    /// The reply. A cancelled waiter gets `CancellationError` at once.
    func value() async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let settled: Result<Value, any Error>? = state.withLock { state in
                    if let result = state.result { return result }
                    state.waiter = continuation
                    return nil
                }
                if let settled { continuation.resume(with: settled) }
            }
        } onCancel: {
            settle(.failure(CancellationError()))
        }
    }
}

/// Memory libsmb2 writes a reply into. Freed with the request, unless the bytes were taken.
private final class SMBAllocation {
    private(set) var bytes: UnsafeMutableRawPointer?

    init(byteCount: Int) {
        bytes = calloc(1, max(byteCount, 1))
    }

    deinit {
        free(bytes)
    }

    /// The first `count` bytes as `Data` that owns the memory.
    func takeData(count: Int) -> Data {
        guard count > 0, let taken = bytes else { return Data() }
        bytes = nil
        return Data(bytesNoCopy: taken, count: count, deallocator: .free)
    }
}
