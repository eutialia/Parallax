import Foundation

/// The app's SMB servers, as the rest of the app uses them: their share lists, their shares and
/// the flush. The pool behind them and its connections are not in the face.
public struct SMBConnections: Sendable {
    private let server: any SMBServer
    private let pool: SMBConnectionPool

    package init(server: any SMBServer, clock: any Clock<Duration>) {
        self.server = server
        pool = SMBConnectionPool(server: server, clock: clock)
    }

    /// Connections to real servers. Every deadline is counted on `clock`.
    public static func live(clock: any Clock<Duration>) -> SMBConnections {
        SMBConnections(server: LibSMB2Server(clock: clock), clock: clock)
    }

    /// The server's disk shares, without those whose names end in `$`.
    public func shares(_ credentials: SMBCredentials) async throws -> [OfferedShare] {
        try await listSMBShares(credentials, on: server)
    }

    /// One share, signed in to as the account.
    public func share(_ credentials: SMBCredentials, _ name: String) -> any FileShare {
        PooledSMBShare(pool: pool, target: SMBConnectionTarget(credentials: credentials, share: name))
    }

    /// Closes every unused connection. For the return to the foreground.
    public func flushIdle() async {
        await pool.flushIdle()
    }
}
