import Foundation
import os
import ParallaxCoreTestSupport
import ParallaxFileBrowse

/// An SMB server that exists only in memory. The app reaches it through its own `SMBConnections`:
/// the real pool signs in here, keeps or closes what it signed in, and measures the link, and the
/// real reader opens and reads files here. This answers each connection as a server would.
/// Its shares pass the cases every share passes (`FileShareContractCases`).
///
/// A scenario scripts what its folders list and its files hold, makes a request fail, or holds
/// requests at a gate, and reads back what was asked of it: sign-ins, the connections the app
/// keeps open, and every listing, open and read. A request held at a gate meets the real
/// connection's deadline on `clock`: `smbRequestDeadline` after it was asked, a sign-in fails as
/// `timedOut`, and any other request closes its connection, failing every request on it as
/// `timedOut`. That deadline outlives a caller who stopped waiting, except a sign-in's, whose
/// connection closes with the caller.
public final class InMemorySMBServer: SMBServer, Sendable {

    /// The clock a sign-in's latency and every request's deadline are counted on.
    public let clock: TestClock

    public init(clock: TestClock) {
        self.clock = clock
    }

    /// What asking a file's size does.
    public enum FileSizeOutcome: Sendable {
        /// The length of the file's contents.
        case fromContents
        case reports(UInt64)
        case fails(any Error)
    }

    /// What listing a folder does.
    public enum ListingOutcome: Sendable {
        case entries([FileEntry])
        case fails(any Error)
    }

    /// What listing the server's shares does. A share whose name ends in `$` is hidden, and never listed.
    public enum ShareListOutcome: Sendable {
        case shares([OfferedShare])
        case fails(any Error)
    }

    /// Every sign-in passes here first. Closed, it is a host that never answers.
    public let connectGate = AsyncGate()
    /// Every listing, size and read passes here once signed in. Closed, it is a server that
    /// stopped answering, except that a file still opens. A file's requests waiting here fail as
    /// cancelled when it is released, and every request on a connection fails as `connectionLost`
    /// when the connection closes, or as `timedOut` at a held request's deadline.
    public let operationGate = AsyncGate()
    /// Every size request and read of a file passes here after `operationGate`. Closed, files stop
    /// answering while folders still list.
    public let fileGate = AsyncGate()

    private let state = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var signInHosts: [String] = []
        var signInsWaiting = 0
        var openConnections = 0
        var openFiles = 0
        var latencyByHost: [String: Duration] = [:]
        var password: String?
        var contents: Data?
        var contentsByPath: [String: Data] = [:]
        var fileSizeOutcome = FileSizeOutcome.fromContents
        var listingOutcome = ListingOutcome.fails(FileShareError.notFound)
        var listingScript: [ListingOutcome] = []
        var shareListOutcome = ShareListOutcome.shares([])
        var folders: [FolderKey: [FileEntry]] = [:]
        var readRanges: [Range<UInt64>] = []
        var readPaths: [String] = []
        var listedPaths: [String] = []
        var openedPaths: [String] = []
    }

    // MARK: - What was asked

    /// Sign-ins attempted, refused ones included. A request served by a kept connection adds none.
    public var signIns: Int { signInHosts.count }
    /// The host of every sign-in attempted, in order.
    public var signInHosts: [String] { state.withLock { $0.signInHosts } }
    /// Sign-ins held at `connectGate` whose caller still waits. A caller that stops waiting
    /// closes its connection, so the server sees it go.
    public var signInsWaiting: Int { state.withLock { $0.signInsWaiting } }
    /// Connections signed in and not yet closed, from either end.
    public var openConnections: Int { state.withLock { $0.openConnections } }
    /// Files open and not yet released, on connections still open.
    public var openFiles: Int { state.withLock { $0.openFiles } }
    public var readRanges: [Range<UInt64>] { state.withLock { $0.readRanges } }
    /// The file of every size request and read, in order.
    public var readPaths: [String] { state.withLock { $0.readPaths } }
    /// The folder of every listing, in order. A share's root is `/`.
    public var listedPaths: [String] { state.withLock { $0.listedPaths } }
    /// The file of every open, in order.
    public var openedPaths: [String] { state.withLock { $0.openedPaths } }

    // MARK: - Scripting

    /// How long signing in to `host` takes, counted on `clock`.
    public func setLatency(_ duration: Duration, host: String) {
        state.withLock { $0.latencyByHost[host] = duration }
    }

    /// The bytes of every file that has none of its own. Until this or `setContents(_:atPath:)` is
    /// called, a file is not there.
    public func setContents(_ data: Data) {
        state.withLock { $0.contents = data }
    }

    public func setContents(_ data: Data, atPath path: String) {
        state.withLock { $0.contentsByPath[path] = data }
    }

    public func setFileSizeOutcome(_ outcome: FileSizeOutcome) {
        state.withLock { $0.fileSizeOutcome = outcome }
    }

    /// What a folder with no listing of its own does, once the script has run out. Until this is
    /// called, a folder with no listing of its own is not there.
    public func setListingOutcome(_ outcome: ListingOutcome) {
        state.withLock { $0.listingOutcome = outcome }
    }

    /// What the next listings do, one each, in order.
    public func setListingScript(_ outcomes: [ListingOutcome]) {
        state.withLock { $0.listingScript = outcomes }
    }

    public func setShareListOutcome(_ outcome: ShareListOutcome) {
        state.withLock { $0.shareListOutcome = outcome }
    }

    /// What one folder of one share lists. `path` is share-relative; the root is `""`.
    public func setFolder(_ entries: [FileEntry], share: String, path: String = "") {
        state.withLock { $0.folders[FolderKey(share: share, path: path)] = entries }
    }

    /// Refuses every sign-in that presents another password.
    public func acceptOnly(password: String) {
        state.withLock { $0.password = password }
    }

    /// The app's SMB connections, over a pool of their own, to this server.
    public func connections() -> SMBConnections {
        SMBConnections(server: self, clock: clock)
    }

    package func signIn(_ credentials: SMBCredentials, share: String) async throws -> any SMBServerConnection {
        state.withLock { $0.signInsWaiting += 1 }
        defer { state.withLock { $0.signInsWaiting -= 1 } }
        let waiter = InMemoryWaiter()
        let deadline = InMemoryDeadline(at: clock.now.advanced(by: smbRequestDeadline), on: clock) {
            waiter.finish(.failure(FileShareError.timedOut))
        }
        defer { deadline.stop() }
        try await pass(connectGate, into: waiter, deadline: deadline)
        let (accepted, latency): (Bool, Duration) = state.withLock { state in
            state.signInHosts.append(credentials.host)
            return (state.password.map { $0 == credentials.password } ?? true, state.latencyByHost[credentials.host] ?? .zero)
        }
        guard accepted else { throw FileShareError.signInRefused }
        if latency > .zero { clock.advance(by: latency) }
        state.withLock { $0.openConnections += 1 }
        return InMemoryConnection(server: self, share: share)
    }

    fileprivate func connectionClosed(withOpenFiles files: Int) {
        state.withLock {
            $0.openConnections -= 1
            $0.openFiles -= files
        }
    }

    fileprivate func filesOpened(_ change: Int) {
        state.withLock { $0.openFiles += change }
    }

    /// Passes `gate`, or throws when the caller is cancelled while it waits there. Held at the
    /// gate, the request starts `deadline`, which the gate opening stops.
    func pass(_ gate: AsyncGate, into waiter: InMemoryWaiter, deadline: InMemoryDeadline) async throws {
        Task {
            await gate.pass { deadline.start() }
            deadline.stop()
            waiter.finish(.success(()))
        }
        try await waiter.value()
    }

    // MARK: - Requests

    func recordOpen(_ path: String) {
        state.withLock { $0.openedPaths.append(path) }
    }

    func fileSize(atPath path: String) throws -> UInt64 {
        let outcome = state.withLock { state in
            state.readPaths.append(path)
            return state.fileSizeOutcome
        }
        switch outcome {
        case .fromContents:
            guard let data = state.withLock({ $0.contentsByPath[path] ?? $0.contents }) else { throw FileShareError.notFound }
            return UInt64(data.count)
        case .reports(let size): return size
        case .fails(let error): throw error
        }
    }

    func read(atPath path: String, range: Range<UInt64>) throws -> Data {
        let data = state.withLock { state in
            state.readPaths.append(path)
            state.readRanges.append(range)
            return state.contentsByPath[path] ?? state.contents
        }
        guard let data else { throw FileShareError.notFound }
        guard range.lowerBound < UInt64(data.count) else { return Data() }
        return data.subdata(in: Int(range.lowerBound)..<Int(min(range.upperBound, UInt64(data.count))))
    }

    func list(share: String, path: String) throws -> [FileEntry] {
        let outcome = state.withLock { state -> ListingOutcome in
            state.listedPaths.append(path.isEmpty ? "/" : path)
            if let entries = state.folders[FolderKey(share: share, path: path)] { return .entries(entries) }
            guard !state.listingScript.isEmpty else { return state.listingOutcome }
            return state.listingScript.removeFirst()
        }
        switch outcome {
        case .entries(let entries): return entries
        case .fails(let error): throw error
        }
    }

    func shares() throws -> [OfferedShare] {
        switch state.withLock({ $0.shareListOutcome }) {
        case .shares(let shares): return shares.filter { !$0.name.hasSuffix("$") }
        case .fails(let error): throw error
        }
    }
}

/// One signed-in connection to the server. Like a real one, it closes itself on a transport
/// failure or a refusal, and its requests waiting at a gate then fail.
private final class InMemoryConnection: SMBServerConnection {
    let server: InMemorySMBServer
    let share: String
    private let requests = InMemoryRequests(closedWith: FileShareError.connectionLost)
    /// Files open on this connection, nil once it closed.
    private let openFiles = OSAllocatedUnfairLock<Int?>(initialState: 0)

    init(server: InMemorySMBServer, share: String) {
        self.server = server
        self.share = share
    }

    var isOpen: Bool { !requests.isEnded }

    func close() {
        end(FileShareError.connectionLost)
    }

    func list(_ path: String) async throws -> [FileEntry] {
        try await answer(through: [server.operationGate]) { try self.server.list(share: self.share, path: path) }
    }

    func shares() async throws -> [OfferedShare] {
        try await answer(through: [server.operationGate]) { try self.server.shares() }
    }

    func open(_ path: String) async throws -> any SMBServerFile {
        server.recordOpen(path)
        return try await answer(through: []) {
            guard self.fileCount(by: 1) else { throw FileShareError.connectionLost }
            return InMemoryFile(connection: self, path: path)
        }
    }

    /// Changes the count of open files. False once the connection closed, which closed them all.
    @discardableResult
    func fileCount(by change: Int) -> Bool {
        let counted = openFiles.withLock { count in
            guard let open = count else { return false }
            count = open + change
            return true
        }
        if counted { server.filesOpened(change) }
        return counted
    }

    /// Waits at each gate in turn, then answers. `file`'s release ends the wait as cancelled, and
    /// the request's deadline, `smbRequestDeadline` after it was asked, ends the connection.
    func answer<Value: Sendable>(
        through gates: [AsyncGate], for file: InMemoryRequests? = nil, _ body: @Sendable () throws -> Value
    ) async throws -> Value {
        let due = server.clock.now.advanced(by: smbRequestDeadline)
        do {
            for gate in gates {
                let waiter = InMemoryWaiter()
                let onConnection = try requests.enter(waiter)
                defer { requests.leave(onConnection) }
                let onFile = try file?.enter(waiter)
                defer { onFile.map { file?.leave($0) } }
                let deadline = InMemoryDeadline(at: due, on: server.clock) { self.end(.timedOut) }
                try await server.pass(gate, into: waiter, deadline: deadline)
            }
            guard isOpen else { throw FileShareError.connectionLost }
            return try body()
        } catch let failure as FileShareError {
            if failure.isTransport { end(failure) }
            if case .refused = failure { end(.connectionLost) }
            throw failure
        }
    }

    private func end(_ reason: FileShareError) {
        guard requests.end(reason) else { return }
        let files = openFiles.withLock { count in
            defer { count = nil }
            return count ?? 0
        }
        server.connectionClosed(withOpenFiles: files)
    }
}

private struct InMemoryFile: SMBServerFile {
    let connection: InMemoryConnection
    let path: String
    let requests = InMemoryRequests(closedWith: CancellationError())

    func size() async throws -> UInt64 {
        try await connection.answer(through: gates, for: requests) { try connection.server.fileSize(atPath: path) }
    }

    func read(offset: UInt64, length: Int) async throws -> Data {
        let end = offset.addingReportingOverflow(UInt64(length))
        return try await connection.answer(through: gates, for: requests) {
            try connection.server.read(atPath: path, range: offset..<(end.overflow ? .max : end.partialValue))
        }
    }

    func release() {
        guard requests.end(CancellationError()) else { return }
        connection.fileCount(by: -1)
    }

    private var gates: [AsyncGate] { [connection.server.operationGate, connection.server.fileGate] }
}

/// The requests waiting on a connection or a file, which all fail when it ends.
final class InMemoryRequests: Sendable {
    private struct State {
        var ended: (any Error)?
        var waiting: [Int: InMemoryWaiter] = [:]
        var next = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// What a request made after the end fails with.
    private let closedWith: any Error

    init(closedWith: any Error) {
        self.closedWith = closedWith
    }

    var isEnded: Bool { state.withLock { $0.ended != nil } }

    /// Registers a wait, or throws when this has ended.
    func enter(_ waiter: InMemoryWaiter) throws -> Int {
        let entered: Int? = state.withLock { state in
            guard state.ended == nil else { return nil }
            defer { state.next += 1 }
            state.waiting[state.next] = waiter
            return state.next
        }
        guard let entered else { throw closedWith }
        return entered
    }

    func leave(_ id: Int) {
        state.withLock { _ = $0.waiting.removeValue(forKey: id) }
    }

    /// Fails every waiting request with `reason`. False when it had ended already.
    @discardableResult
    func end(_ reason: any Error) -> Bool {
        let waiting: [InMemoryWaiter]? = state.withLock { state in
            guard state.ended == nil else { return nil }
            state.ended = reason
            defer { state.waiting = [:] }
            return Array(state.waiting.values)
        }
        waiting?.forEach { $0.finish(.failure(reason)) }
        return waiting != nil
    }
}

/// One wait that ends when its gate opens, when the file is closed, or when the caller is
/// cancelled, whichever is first.
final class InMemoryWaiter: Sendable {
    private struct State {
        var result: Result<Void, any Error>?
        var continuation: CheckedContinuation<Void, any Error>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func finish(_ result: Result<Void, any Error>) {
        let continuation: CheckedContinuation<Void, any Error>? = state.withLock { state in
            guard state.result == nil else { return nil }
            state.result = result
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(with: result)
    }

    func value() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let finished: Result<Void, any Error>? = state.withLock { state in
                    if let result = state.result { return result }
                    state.continuation = continuation
                    return nil
                }
                if let finished { continuation.resume(with: finished) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }
}

/// What happens to a request held at a gate at its deadline. Started when the request is held and
/// stopped when it is answered or dropped, whichever comes first.
final class InMemoryDeadline: Sendable {
    private struct State {
        var timer: Task<Void, Never>?
        var stopped = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let due: TestClock.Instant
    private let clock: TestClock
    private let expired: @Sendable () -> Void

    init(at due: TestClock.Instant, on clock: TestClock, expired: @escaping @Sendable () -> Void) {
        self.due = due
        self.clock = clock
        self.expired = expired
    }

    func start() {
        state.withLock { state in
            guard !state.stopped, state.timer == nil else { return }
            state.timer = Task { [due, clock, expired] in
                guard (try? await clock.sleep(until: due)) != nil else { return }
                expired()
            }
        }
    }

    func stop() {
        state.withLock { state in
            state.stopped = true
            return state.timer
        }?.cancel()
    }
}

/// A folder of a share, with the path's slashes trimmed so `/` and `""` name the same root.
struct FolderKey: Hashable {
    let share: String
    let path: String

    init(share: String, path: String) {
        self.share = share
        self.path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
