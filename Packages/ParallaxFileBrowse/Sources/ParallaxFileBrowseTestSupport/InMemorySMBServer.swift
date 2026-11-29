import Foundation
import os
import ParallaxCoreTestSupport
import ParallaxFileBrowse

/// An SMB server that exists only in memory, behind the same `SMBConnections` face the app uses.
/// Its shares pass the cases every share passes (`FileShareContractCases`).
///
/// A scenario scripts what its folders list and its files hold, makes a request fail, or holds
/// requests at a gate, and reads back what was asked of it. Sign-ins are kept and reused the way
/// the real pool keeps them, so a scenario can tell a file that gave its connection back from
/// one that did not.
public final class InMemorySMBServer: @unchecked Sendable {

    /// The clock a sign-in's latency is counted on.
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

    /// What listing the server's shares does.
    public enum ShareListOutcome: Sendable {
        case shares([OfferedShare])
        case fails(any Error)
    }

    /// Every sign-in passes here first. Closed, it is a host that never answers.
    public let connectGate = AsyncGate()
    /// Every listing, size and read passes here once signed in. Closed, it is a server that
    /// stopped answering. A file's requests waiting here fail as cancelled when it is closed.
    public let operationGate = AsyncGate()

    private let state = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var signIns = 0
        var flushes = 0
        /// Unused signed-in connections, by what they were signed in as.
        var idle: [String: Int] = [:]
        var linkClasses: [String: LinkClass] = [:]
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
    }

    // MARK: - What was asked

    /// Sign-ins attempted, refused ones included. A request served by a kept connection adds none.
    public var signIns: Int { state.withLock { $0.signIns } }
    /// Times the app closed its unused connections.
    public var flushes: Int { state.withLock { $0.flushes } }
    public var readRanges: [Range<UInt64>] { state.withLock { $0.readRanges } }
    /// The file of every size request and read, in order.
    public var readPaths: [String] { state.withLock { $0.readPaths } }
    /// The folder of every listing, in order. A share's root is `/`.
    public var listedPaths: [String] { state.withLock { $0.listedPaths } }

    // MARK: - Scripting

    /// How long signing in to `host` takes. 300 ms or more makes the host wan.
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

    /// The face the app is given.
    public func connections() -> SMBConnections {
        SMBConnections(
            shares: { credentials in
                try await self.signIn(Target(credentials: credentials, share: "IPC$"))
                try await self.pass(self.operationGate)
                return try self.shares()
            },
            share: { InMemoryShare(world: self, target: Target(credentials: $0, share: $1)) },
            flushIdle: {
                self.state.withLock {
                    $0.flushes += 1
                    $0.idle = [:]
                }
            }
        )
    }

    // MARK: - Connections

    /// What one connection is signed in as.
    struct Target: Sendable {
        let credentials: SMBCredentials
        let share: String
        var host: String { credentials.host }
    }

    func linkClass(host: String) -> LinkClass? {
        state.withLock { $0.linkClasses[host] }
    }

    /// Takes an unused connection signed in as `target`, or signs in.
    func borrow(_ target: Target) async throws {
        let key = Self.key(target)
        let kept = state.withLock { state in
            guard let count = state.idle[key], count > 0 else { return false }
            state.idle[key] = count - 1
            return true
        }
        if kept { return }
        let latency = try await signIn(target)
        state.withLock { $0.linkClasses[target.host] = latency < .milliseconds(300) ? .lan : .wan }
    }

    func giveBack(_ target: Target) {
        state.withLock { $0.idle[Self.key(target), default: 0] += 1 }
    }

    /// One sign-in, and how long it took.
    @discardableResult
    func signIn(_ target: Target) async throws -> Duration {
        try await pass(connectGate)
        let (accepted, latency): (Bool, Duration) = state.withLock { state in
            state.signIns += 1
            return (state.password.map { $0 == target.credentials.password } ?? true, state.latencyByHost[target.host] ?? .zero)
        }
        guard accepted else { throw FileShareError.signInRefused }
        if latency > .zero { clock.advance(by: latency) }
        return latency
    }

    private static func key(_ target: Target) -> String {
        let account = target.credentials
        return [account.host, account.domain, account.username, target.share, account.password].joined(separator: "\u{0}")
    }

    /// Passes `gate`, or throws when the caller is cancelled while it waits there.
    func pass(_ gate: AsyncGate, into waiter: InMemoryWaiter = InMemoryWaiter()) async throws {
        Task {
            await gate.pass()
            waiter.finish(.success(()))
        }
        try await waiter.value()
    }

    // MARK: - Requests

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
        case .shares(let shares): return shares
        case .fails(let error): throw error
        }
    }
}

private struct InMemoryShare: FileShare {
    let world: InMemorySMBServer
    let target: InMemorySMBServer.Target

    var name: String { target.share }

    func list(_ path: String) async throws -> [FileEntry] {
        try await world.borrow(target)
        defer { world.giveBack(target) }
        try await world.pass(world.operationGate)
        return try world.list(share: target.share, path: path)
    }

    func open(_ path: String) -> any RemoteFile {
        InMemoryFile(world: world, target: target, path: path)
    }

    var linkClass: LinkClass? {
        get async { world.linkClass(host: target.host) }
    }

    func measureLinkClass() async -> LinkClass? {
        if let known = world.linkClass(host: target.host) { return known }
        guard (try? await world.borrow(target)) != nil else { return nil }
        world.giveBack(target)
        return world.linkClass(host: target.host)
    }
}

private actor InMemoryFile: RemoteFile {
    private let world: InMemorySMBServer
    private let target: InMemorySMBServer.Target
    private let path: String
    private var holdsConnection = false
    private var isClosed = false
    private var isUnreusable = false
    private var transportFaulted = false
    private var waiting: [Int: InMemoryWaiter] = [:]
    private var nextRequest = 0

    init(world: InMemorySMBServer, target: InMemorySMBServer.Target, path: String) {
        self.world = world
        self.target = target
        self.path = path
    }

    var hadTransportFault: Bool { transportFaulted }

    var fileSize: UInt64 {
        get async throws {
            try await request { try self.world.fileSize(atPath: self.path) }
        }
    }

    func read(offset: UInt64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        let end = offset.addingReportingOverflow(UInt64(length))
        return try await request {
            try self.world.read(atPath: self.path, range: offset..<(end.overflow ? .max : end.partialValue))
        }
    }

    func markUnreusable() {
        isUnreusable = true
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        for waiter in waiting.values { waiter.finish(.failure(CancellationError())) }
        if holdsConnection, !isUnreusable, !transportFaulted { world.giveBack(target) }
        holdsConnection = false
    }

    private func request<Value: Sendable>(_ answer: @Sendable () throws -> Value) async throws -> Value {
        do {
            guard !isClosed else { throw CancellationError() }
            if !holdsConnection {
                try await world.borrow(target)
                guard !isClosed else {
                    world.giveBack(target)
                    throw CancellationError()
                }
                holdsConnection = true
            }
            let waiter = InMemoryWaiter()
            let id = nextRequest
            nextRequest += 1
            waiting[id] = waiter
            defer { waiting[id] = nil }
            try await world.pass(world.operationGate, into: waiter)
            return try answer()
        } catch {
            if let failure = error as? FileShareError, failure.isTransport { transportFaulted = true }
            throw error
        }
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

/// A folder of a share, with the path's slashes trimmed so `/` and `""` name the same root.
struct FolderKey: Hashable {
    let share: String
    let path: String

    init(share: String, path: String) {
        self.share = share
        self.path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
