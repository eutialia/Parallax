import Foundation

/// An SMB server as the pool reaches it: each sign-in is one connection of its own.
///
/// The app's servers are reached over libsmb2 (`LibSMB2Server`). Everything above a connection
/// (the pool, its reuse and flushes, link classes, the reader's open and overlapping reads) is the
/// same whatever answers here.
package protocol SMBServer: Sendable {
    /// Signs in to `share` as the account. Throws `FileShareError` as the server refused or the
    /// network failed.
    func signIn(_ credentials: SMBCredentials, share: String) async throws -> any SMBServerConnection
}

/// How long any request, the sign-in included, may go without its reply. A request still
/// unanswered then closes its connection, and every request on it fails as `timedOut`.
package let smbRequestDeadline: Duration = .seconds(20)

/// One signed-in connection. A transport failure, a request with no reply at its deadline, or a
/// refusal the connection cannot recover from closes it.
package protocol SMBServerConnection: Sendable {
    /// False once the connection closed, from either end.
    var isOpen: Bool { get }
    /// Closes the connection. Requests still on it fail as `connectionLost`.
    func close()
    /// One folder level. `path` is share-relative; empty is the share's root.
    func list(_ path: String) async throws -> [FileEntry]
    /// The server's disk shares, without those whose names end in `$`. Asked on a connection
    /// signed in to `IPC$`.
    func shares() async throws -> [OfferedShare]
    /// Opens `path` for reading, until the file is released.
    func open(_ path: String) async throws -> any SMBServerFile
}

/// A file open on one connection.
package protocol SMBServerFile: Sendable {
    func size() async throws -> UInt64
    /// Up to `length` bytes at `offset`, and fewer only at the end of the file. Reads may overlap.
    func read(offset: UInt64, length: Int) async throws -> Data
    /// Ends the use of the file. Requests still waiting on it fail as cancelled at once.
    func release()
}

/// The app's real servers, over libsmb2. Every deadline is counted on `clock`.
struct LibSMB2Server: SMBServer {
    let clock: any Clock<Duration>

    func signIn(_ credentials: SMBCredentials, share: String) async throws -> any SMBServerConnection {
        try await SMBConnection.connect(to: SMBConnectionTarget(credentials: credentials, share: share), clock: clock)
    }
}
