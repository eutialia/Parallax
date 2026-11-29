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
    /// The server answered with a refusal that is none of the above.
    case refused(status: UInt32)

    /// Whether the link failed, as opposed to the server answering no.
    public var isTransport: Bool {
        self == .connectionLost || self == .timedOut
    }
}
