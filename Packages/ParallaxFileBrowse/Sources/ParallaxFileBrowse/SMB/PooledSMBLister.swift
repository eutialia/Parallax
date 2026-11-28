import Foundation
import ParallaxCore

/// `SMBLister` over the app's connection pool.
///
/// Browsing borrows from the same pool the readers use, so opening a folder and then playing a
/// file in it signs in once.
struct PooledSMBLister: SMBLister {
    let pool: SMBConnectionPool
    let credentials: SMBCredentials
    let clock: any Clock<Duration>

    /// Signs in to `IPC$`, asks, and closes: the pool keys on a share and this call has none.
    func listShares() async throws -> [SMBShare] {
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

    /// One folder level. A connection that was signed in before this call and turns out dead is
    /// replaced once: after the device slept, the pool's connections are dead and the server is
    /// fine. A new connection that fails is the server's answer.
    func list(share: String, path: String) async throws -> [SMBDirectoryEntry] {
        let target = SMBConnectionTarget(credentials: credentials, share: share)
        do {
            return try await list(path, on: target, requireFresh: false)
        } catch let failure as DeadWarmConnection {
            SMBDiagnostics.lister.notice("list retry \(share) after \(failure.underlying.networkDiagnostic)")
            return try await list(path, on: target, requireFresh: true)
        }
    }

    private func list(_ path: String, on target: SMBConnectionTarget, requireFresh: Bool) async throws -> [SMBDirectoryEntry] {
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
            if borrowed.isWarm, !requireFresh, let failure = error as? SMBError, failure == .connectionLost {
                throw DeadWarmConnection(underlying: failure)
            }
            throw error
        }
    }

    private struct DeadWarmConnection: Error {
        let underlying: SMBError
    }
}
