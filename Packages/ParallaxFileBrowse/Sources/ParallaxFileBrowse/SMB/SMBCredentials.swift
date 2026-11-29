import Foundation

/// One SMB share advertised by a server (name + optional comment/remark).
public struct SMBShare: Sendable, Hashable {
    public let name: String
    public let comment: String
    public init(name: String, comment: String) {
        self.name = name
        self.comment = comment
    }
}

/// The account an SMB server is signed in to with.
///
/// A value type rather than four loose `String`s because the app passes these across a closure
/// boundary, and Swift function types cannot carry argument
/// labels: three interchangeable strings in a row is a silent-transposition trap, and a swapped
/// password/domain compiles cleanly then fails as a sign-in refusal that reads like the server's
/// fault. The password is never logged, never placed in a URL, and folded into the pool key only
/// as a digest.
public struct SMBCredentials: Sendable {
    /// Bare SMB host, e.g. `"192.168.1.10"` (no scheme, no userinfo).
    public let host: String
    public let username: String
    public let password: String
    /// SMB/NT domain or workgroup (e.g. `"WORKGROUP"`). Empty is allowed.
    public let domain: String

    public init(host: String, username: String, password: String, domain: String = "") {
        self.host = host
        self.username = username
        self.password = password
        self.domain = domain
    }
}
