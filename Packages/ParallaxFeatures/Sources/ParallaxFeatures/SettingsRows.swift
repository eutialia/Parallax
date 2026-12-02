import Foundation
import ParallaxJellyfin

/// A signed-in Jellyfin server in the settings list.
public nonisolated struct JellyfinServerRow: Identifiable, Hashable, Sendable {
    public let session: Session

    public init(session: Session) {
        self.session = session
    }

    public var id: ServerID { session.id }
    public var title: String { session.serverName }
    public var subtitle: String { "Jellyfin · \(session.displayHost)" }
    /// The subtitle for a row with one line, which has no room for the address.
    public var shortSubtitle: String { "Jellyfin" }
}

/// A Jellyfin server Parallax still has on file but cannot sign requests for: its token was lost
/// from the Keychain or rejected by the server.
public nonisolated struct SignedOutServerRow: Identifiable, Hashable, Sendable {
    public let id: ServerID
    public let title: String
    /// The host, read the way a signed-in server's row reads it.
    let host: String
    /// The full address to sign in again with. The host alone drops the scheme and port, and would
    /// not connect.
    public let signInAddress: String

    public init?(_ server: PersistedServer) {
        guard case .jellyfin(let data) = server.kind else { return nil }
        id = server.id
        title = data.serverName
        host = data.serverURL.host() ?? data.serverName
        signInAddress = data.serverURL.absoluteString
    }

    public var subtitle: String { "Jellyfin · \(host) · Signed out" }
    /// The subtitle for a row with one line, which has no room for the address.
    public var shortSubtitle: String { "Jellyfin · Signed out" }
    public var promptTitle: String { "Signed out of \(title)" }
    /// Names no cause: a lost Keychain slot and a revoked token look the same to the user, and
    /// the way back is the same.
    public var promptMessage: String {
        "Parallax is signed out of \(host). Sign in again to restore this server, or remove it."
    }
}

/// A saved SMB or WebDAV server in the settings list.
public nonisolated struct FileServerRow: Identifiable, Hashable, Sendable {
    public let ref: FileServerRef

    public init(ref: FileServerRef) {
        self.ref = ref
    }

    public var id: ServerID { ref.id }
    public var title: String { ref.data.displayName }
    /// "SMB · 2 shares", "WebDAV · 1 folder".
    public var subtitle: String { ref.data.meta }
    public var systemImage: String { ref.data.systemImage }
}
