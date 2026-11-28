import Foundation
import ParallaxCore

/// The app's signed-in SMB connections, kept between uses.
///
/// A sign-in is four to six round trips, which over a VPN is most of the cost of a thumbnail or a
/// folder. A borrower takes a connection that is already signed in when one is unused, and signs
/// in only when none is.
///
/// The pool keys a connection by host, domain, user, share and a digest of the password, so a
/// changed password never reuses a session the old one opened. The password itself is not stored
/// here and is never logged.
actor SMBConnectionPool {
    /// Unused connections kept per share. Past this the oldest is closed.
    static let maxIdlePerShare = 4
    /// How long a connection may sit unused before it is closed. A share's last one is kept.
    static let idleLimit: Duration = .seconds(60)
    static let sweepInterval: Duration = .seconds(30)
    /// How long a host whose measuring sign-in failed is left alone.
    static let probeBackoff: Duration = .seconds(60)

    /// A connection out of the pool, to be given back with `checkin`.
    struct Borrowed: Sendable {
        let connection: SMBConnection
        /// Whether it was signed in before this borrow. Only such a one can be dead without the
        /// server being unreachable.
        let isWarm: Bool
        fileprivate let key: SMBConnectionKey
        fileprivate let epoch: Int
    }

    private struct Idle {
        let connection: SMBConnection
        let since: Duration
    }

    private enum HostLink {
        /// One sign-in is measuring the host. Others asking meanwhile wait for it.
        case probing(Task<SMBLinkClass?, Never>)
        case failed(at: Duration)
        case measured(SMBLinkHistory)
    }

    private let clock: any Clock<Duration>
    /// Time on `clock` since the pool was made.
    private let uptime: @Sendable () -> Duration
    /// Oldest first.
    private var idle: [SMBConnectionKey: [Idle]] = [:]
    private var links: [String: HostLink] = [:]
    /// Counts foreground returns. A borrow from before the latest one is closed at check-in.
    private var flushEpoch = 0
    private var sweep: Task<Void, Never>?

    init(clock: any Clock<Duration>) {
        self.clock = clock
        uptime = Self.stopwatch(on: clock)
    }

    deinit {
        sweep?.cancel()
    }

    private static func stopwatch<C: Clock>(on clock: C) -> @Sendable () -> Duration where C.Duration == Duration {
        let origin = clock.now
        return { origin.duration(to: clock.now) }
    }

    /// A connection signed in to `target`'s share: an unused one when there is one, else a new
    /// sign-in. Never waits for another borrower.
    ///
    /// - Parameter requireFresh: sign in anew and close the share's unused connections. For a
    ///   borrower that just found one of them dead: after the device slept they all are.
    func checkout(_ target: SMBConnectionTarget, requireFresh: Bool = false) async throws -> Borrowed {
        startSweep()
        reapIdle()
        let key = target.key
        if requireFresh {
            for entry in idle.removeValue(forKey: key) ?? [] { entry.connection.close() }
        } else if var entries = idle[key], let newest = entries.popLast() {
            idle[key] = entries.isEmpty ? nil : entries
            return Borrowed(connection: newest.connection, isWarm: true, key: key, epoch: flushEpoch)
        }

        let start = uptime()
        SMBDiagnostics.pool.info("→ sign in \(target.host)/\(target.share)")
        let connection: SMBConnection
        do {
            connection = try await SMBConnection.connect(to: target, clock: clock)
        } catch {
            SMBDiagnostics.pool.error("← sign in FAILED \(target.host)/\(target.share) error=\(error.networkDiagnostic)")
            throw error
        }
        let elapsed = uptime() - start
        SMBDiagnostics.pool.info("← sign in ok \(target.host)/\(target.share) in \(elapsed)")
        let prior: SMBLinkHistory? = if case .measured(let history) = links[target.host] { history } else { nil }
        links[target.host] = .measured(.after(prior, connectTook: elapsed))
        // Stamped after the sign-in: a foreground return during it was about older sockets.
        return Borrowed(connection: connection, isWarm: false, key: key, epoch: flushEpoch)
    }

    /// Takes a borrowed connection back. One that closed while it was out, or that was borrowed
    /// before the latest foreground return, is not kept.
    func checkin(_ borrowed: Borrowed) {
        guard borrowed.connection.isOpen, borrowed.epoch >= flushEpoch else {
            borrowed.connection.close()
            return
        }
        reapIdle()
        var entries = idle[borrowed.key] ?? []
        entries.append(Idle(connection: borrowed.connection, since: uptime()))
        let excess = max(0, entries.count - Self.maxIdlePerShare)
        for entry in entries.prefix(excess) { entry.connection.close() }
        idle[borrowed.key] = Array(entries.dropFirst(excess))
    }

    /// Closes every unused connection, and marks every borrowed one to be closed at check-in.
    /// For the return to the foreground: the system killed the sockets while the app slept.
    func flushIdle() {
        flushEpoch += 1
        let closed = idle.values.reduce(0) { $0 + $1.count }
        for entry in idle.values.joined() { entry.connection.close() }
        idle = [:]
        SMBDiagnostics.pool.mark("flushIdle epoch=\(flushEpoch) closed=\(closed)")
    }

    /// How `host`'s sign-ins have gone, nil before the first one finished.
    func linkClass(host: String) -> SMBLinkClass? {
        guard case .measured(let history) = links[host] else { return nil }
        return history.linkClass
    }

    /// `linkClass`, signing in once to measure a host nobody has signed in to. The connection goes
    /// into the pool, so the first real request uses it. nil when that sign-in fails.
    func ensureLinkClass(_ target: SMBConnectionTarget) async -> SMBLinkClass? {
        switch links[target.host] {
        case .measured(let history):
            return history.linkClass
        case .probing(let probe):
            return await probe.value
        case .failed(let at) where uptime() - at < Self.probeBackoff:
            return nil
        case .failed, nil:
            break
        }
        let probe = Task { [weak self] () -> SMBLinkClass? in
            guard let self else { return nil }
            guard let borrowed = try? await self.checkout(target) else {
                await self.probeFailed(host: target.host)
                return nil
            }
            await self.checkin(borrowed)
            return await self.linkClass(host: target.host)
        }
        links[target.host] = .probing(probe)
        return await probe.value
    }

    private func probeFailed(host: String) {
        guard case .probing = links[host] else { return }
        links[host] = .failed(at: uptime())
    }

    /// Closes connections unused for `idleLimit`, except the newest one of each share. The browse
    /// screen's connection is the one that sits unused, and closing it made every folder pay a
    /// sign-in while the pool still held connections to the same share.
    private func reapIdle() {
        let now = uptime()
        for (key, entries) in idle {
            let fresh = entries.filter { now - $0.since < Self.idleLimit }
            let kept = fresh.isEmpty ? entries.suffix(1) : fresh[...]
            for entry in entries.dropLast(kept.count) { entry.connection.close() }
            idle[key] = Array(kept)
        }
    }

    private func startSweep() {
        guard sweep == nil else { return }
        sweep = Task { [weak self, clock] in
            while !Task.isCancelled {
                try? await clock.sleep(for: Self.sweepInterval)
                await self?.reapIdle()
            }
        }
    }
}

// MARK: - Link class

/// Whether a host is on the same network or across a tunnel, read off how long signing in takes.
/// It steers how hard thumbnails are fetched. It says nothing about throughput.
public enum SMBLinkClass: Sendable, Equatable {
    case lan
    case wan
}

/// What the sign-ins to one host have shown so far.
struct SMBLinkHistory: Sendable, Equatable {
    /// A sign-in on the same network settles in tens of milliseconds. Over a 130 ms VPN its four
    /// round trips take half a second.
    static let lanThreshold: Duration = .milliseconds(300)

    let linkClass: SMBLinkClass
    /// How many sign-ins in a row, up to the latest, were slow.
    let slowRun: Int

    /// The history after one more sign-in. A fast one makes the host lan at once. A slow one
    /// makes a lan host wan only as the second in a row: the first slow sign-in after a wake is
    /// the radio and the disks waking up, and nothing measures again once a connection is kept.
    static func after(_ prior: SMBLinkHistory?, connectTook elapsed: Duration) -> SMBLinkHistory {
        guard elapsed >= lanThreshold else { return SMBLinkHistory(linkClass: .lan, slowRun: 0) }
        let slowRun = (prior?.slowRun ?? 0) + 1
        let staysLan = prior?.linkClass == .lan && slowRun < 2
        return SMBLinkHistory(linkClass: staysLan ? .lan : .wan, slowRun: slowRun)
    }
}

// MARK: - Target and key

/// What a pooled connection is kept under. The password is in it only as a SHA-256 digest.
struct SMBConnectionKey: Hashable, Sendable {
    let host: String
    let domain: String
    let username: String
    let share: String
    let passwordDigest: String
}

/// Everything needed to sign in to one share. The password is here and nowhere else: not in the
/// pool's key, not in a URL, not in a log.
public struct SMBConnectionTarget: Sendable {
    public let host: String
    public let username: String
    public let password: String
    public let domain: String
    public let share: String

    public init(host: String, username: String, password: String, domain: String = "", share: String) {
        self.host = host
        self.username = username
        self.password = password
        self.domain = domain
        self.share = share
    }

    public init(credentials: SMBCredentials, share: String) {
        self.init(
            host: credentials.host,
            username: credentials.username,
            password: credentials.password,
            domain: credentials.domain,
            share: share
        )
    }

    var key: SMBConnectionKey {
        SMBConnectionKey(
            host: host, domain: domain, username: username, share: share,
            passwordDigest: Data(password.utf8).sha256Hex
        )
    }
}
