import Foundation

/// The app's SMB servers, as the rest of the app uses them: their share lists, their shares and
/// the flush. The pool behind them and its connections are not in the face.
public struct SMBConnections: Sendable {
    /// The server's disk shares, without those whose names end in `$`.
    public let shares: @Sendable (SMBCredentials) async throws -> [OfferedShare]
    /// One share, signed in to as the account.
    public let share: @Sendable (SMBCredentials, _ name: String) -> any FileShare
    /// Closes every unused connection. For the return to the foreground.
    public let flushIdle: @Sendable () async -> Void

    public init(
        shares: @escaping @Sendable (SMBCredentials) async throws -> [OfferedShare],
        share: @escaping @Sendable (SMBCredentials, _ name: String) -> any FileShare,
        flushIdle: @escaping @Sendable () async -> Void
    ) {
        self.shares = shares
        self.share = share
        self.flushIdle = flushIdle
    }

    /// Connections to real servers. Every deadline is counted on `clock`.
    public static func live(clock: any Clock<Duration>) -> SMBConnections {
        let pool = SMBConnectionPool(clock: clock)
        return SMBConnections(
            shares: { try await listSMBShares($0, clock: clock) },
            share: { PooledSMBShare(pool: pool, target: SMBConnectionTarget(credentials: $0, share: $1)) },
            flushIdle: { await pool.flushIdle() }
        )
    }
}
