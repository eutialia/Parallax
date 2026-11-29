import Foundation
import ParallaxCore

/// The server's disk shares, without those whose names end in `$`. Signs in to `IPC$`, asks, and
/// closes: the pool keys on a share and this call has none.
func listSMBShares(_ credentials: SMBCredentials, clock: any Clock<Duration>) async throws -> [OfferedShare] {
    SMBDiagnostics.lister.info("→ listShares \(credentials.host)")
    do {
        let connection = try await SMBConnection.connect(
            to: SMBConnectionTarget(credentials: credentials, share: "IPC$"), clock: clock)
        defer { connection.close() }
        let shares = try await connection.shares()
        SMBDiagnostics.lister.info("← listShares ok \(credentials.host) shares=\(shares.count)")
        return shares
    } catch {
        SMBDiagnostics.lister.error("← listShares FAILED \(credentials.host) error=\(error.networkDiagnostic)")
        throw error
    }
}

/// One share over the app's connection pool. Browsing borrows from the same pool the files use,
/// so opening a folder and then playing a file in it signs in once.
struct PooledSMBShare: FileShare {
    let pool: SMBConnectionPool
    let target: SMBConnectionTarget

    var name: String { target.share }

    func open(_ path: String) -> any RemoteFile {
        SMBRandomAccessReader(pool: pool, target: target, path: path)
    }

    var linkClass: LinkClass? {
        get async { await pool.linkClass(host: target.host) }
    }

    func measureLinkClass() async -> LinkClass? {
        await pool.ensureLinkClass(target)
    }

    /// One folder level. A connection that was signed in before this call and turns out dead is
    /// replaced once: after the device slept, the pool's connections are dead and the server is
    /// fine. A new connection that fails is the server's answer.
    func list(_ path: String) async throws -> [FileEntry] {
        do {
            return try await list(path, on: target, requireFresh: false)
        } catch let failure as DeadWarmConnection {
            SMBDiagnostics.lister.notice("list retry \(target.share) after \(failure.underlying.networkDiagnostic)")
            return try await list(path, on: target, requireFresh: true)
        }
    }

    private func list(_ path: String, on target: SMBConnectionTarget, requireFresh: Bool) async throws -> [FileEntry] {
        let borrowed = try await pool.checkout(target, requireFresh: requireFresh)
        SMBDiagnostics.lister.info(
            "→ list \(target.host)/\(target.share)/\(DiagnosticsRedaction.path(path)) warm=\(borrowed.isWarm)")
        do {
            let entries = try await borrowed.connection.list(path)
            await pool.checkin(borrowed)
            SMBDiagnostics.lister.info("← list ok \(target.share) entries=\(entries.count)")
            return entries
        } catch {
            // The pool keeps it when it is still open: the server said no, or the caller left.
            await pool.checkin(borrowed)
            SMBDiagnostics.lister.error("← list FAILED \(target.share) warm=\(borrowed.isWarm) error=\(error.networkDiagnostic)")
            // A kept connection whose socket is gone says nothing about the server. One that got
            // no reply for a whole deadline does: a second deadline would only double the wait.
            if borrowed.isWarm, !requireFresh, let failure = error as? FileShareError, failure == .connectionLost {
                throw DeadWarmConnection(underlying: failure)
            }
            throw error
        }
    }

    private struct DeadWarmConnection: Error {
        let underlying: FileShareError
    }
}
