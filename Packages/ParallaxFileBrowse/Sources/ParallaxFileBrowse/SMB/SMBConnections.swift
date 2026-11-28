import Foundation

/// The app's SMB connections, as the rest of the app uses them: listers, readers, the link class
/// and the flush. The pool behind them and its connections are not in the face.
public struct SMBConnections: Sendable {
    /// A lister for one account.
    public let lister: @Sendable (SMBCredentials) -> any SMBLister
    /// A reader for one file. It borrows a connection on first use.
    public let reader: @Sendable (_ target: SMBConnectionTarget, _ path: String) -> any SMBShareReading
    /// How the host's sign-ins have gone, nil before one finished.
    public let linkClass: @Sendable (_ host: String) async -> SMBLinkClass?
    /// `linkClass`, signing in once to measure a host nobody has signed in to.
    public let ensureLinkClass: @Sendable (SMBConnectionTarget) async -> SMBLinkClass?
    /// Closes every unused connection. For the return to the foreground.
    public let flushIdle: @Sendable () async -> Void

    public init(
        lister: @escaping @Sendable (SMBCredentials) -> any SMBLister,
        reader: @escaping @Sendable (_ target: SMBConnectionTarget, _ path: String) -> any SMBShareReading,
        linkClass: @escaping @Sendable (_ host: String) async -> SMBLinkClass?,
        ensureLinkClass: @escaping @Sendable (SMBConnectionTarget) async -> SMBLinkClass?,
        flushIdle: @escaping @Sendable () async -> Void
    ) {
        self.lister = lister
        self.reader = reader
        self.linkClass = linkClass
        self.ensureLinkClass = ensureLinkClass
        self.flushIdle = flushIdle
    }

    /// Connections to real servers. Every deadline is counted on `clock`.
    public static func live(clock: any Clock<Duration>) -> SMBConnections {
        let pool = SMBConnectionPool(clock: clock)
        return SMBConnections(
            lister: { PooledSMBLister(pool: pool, credentials: $0, clock: clock) },
            reader: { SMBRandomAccessReader(pool: pool, target: $0, path: $1) },
            linkClass: { await pool.linkClass(host: $0) },
            ensureLinkClass: { await pool.ensureLinkClass($0) },
            flushIdle: { await pool.flushIdle() }
        )
    }
}
