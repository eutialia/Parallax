/// Why a request to a share failed. Carries no credential material.
public enum FileShareError: Error, Sendable, Equatable {
    /// The server refused the account or its password.
    case signInRefused
    /// The account is signed in and may not open this share or item.
    case permissionDenied
    /// The share, folder or file is not there.
    case notFound
    /// The socket died, never connected, or the host name did not resolve.
    case connectionLost
    /// No reply arrived before the request's deadline.
    case timedOut
    /// The server sent the whole file where a part of it was asked for, so every read would
    /// download all of it.
    case cannotSeek
    /// The server's TLS certificate is not one the device trusts.
    case untrustedCertificate
    /// The address answers, but not as a WebDAV server.
    case notWebDAV
    /// The server asks for a kind of sign-in other than a user name and password sent as Basic,
    /// named by `scheme`, such as Digest.
    case unsupportedSignIn(scheme: String)
    /// The server answered with a refusal that is none of the above: an NT status for SMB, an
    /// HTTP status for WebDAV.
    case refused(status: UInt32)

    /// Whether the link failed, as opposed to the server answering no.
    public var isTransport: Bool {
        self == .connectionLost || self == .timedOut
    }
}
