import Foundation

// The discriminated shape `ServerStore` writes to `UserDefaults`. A persisted
// server is one of several source kinds; the secret (Jellyfin bearer token, or a
// file server's password) is never stored here — it lives in the Keychain, keyed
// by the server's `id`.

/// Jellyfin-specific persisted metadata. Carries exactly the fields the legacy
/// flat `PersistedSession` held, so a v1 user migrates with no data loss.
public struct JellyfinServerData: Sendable, Hashable, Codable {
    public let serverURL: URL
    public let serverName: String
    public let user: UserSnapshot

    public init(serverURL: URL, serverName: String, user: UserSnapshot) {
        self.serverURL = serverURL
        self.serverName = serverName
        self.user = user
    }
}

/// SMB-specific persisted metadata: one record per *server* (host). The selected
/// `shares` are the libraries; each share's root is browsed in-app. The password is
/// NOT held here — it lives in the Keychain under the server's id.
public struct SMBServerData: Sendable, Hashable, Codable {
    public let host: String
    public let username: String
    public let domain: String
    public let shares: [String]

    public init(host: String, username: String, domain: String, shares: [String]) {
        self.host = host
        self.username = username
        self.domain = domain
        self.shares = shares
    }
}

/// A WebDAV server: its address, and the top-level folders under it that are the libraries,
/// as `SMBServerData.shares` are. The password is NOT held here.
public struct WebDAVServerData: Sendable, Hashable, Codable {
    /// The folder the picked folders sit in, as typed: scheme, host, port and path.
    public let address: URL
    public let username: String
    public let folders: [String]

    public init(address: URL, username: String, folders: [String]) {
        self.address = address
        self.username = username
        self.folders = folders
    }
}

/// A server that holds files and no metadata: SMB or WebDAV. Browsing, playback, resume and
/// thumbnails treat both alike.
public enum FileServerData: Sendable, Hashable {
    case smb(SMBServerData)
    case webdav(WebDAVServerData)

    /// The shares or folders the user picked, which are its libraries.
    public var shares: [String] {
        switch self {
        case .smb(let data): data.shares
        case .webdav(let data): data.folders
        }
    }

    /// The same server with other shares or folders picked.
    public func picking(_ shares: [String]) -> FileServerData {
        switch self {
        case .smb(let data):
            .smb(SMBServerData(host: data.host, username: data.username, domain: data.domain, shares: shares))
        case .webdav(let data):
            .webdav(WebDAVServerData(address: data.address, username: data.username, folders: shares))
        }
    }

    /// The account the server is signed in to as. Empty is a guest.
    public var username: String {
        switch self {
        case .smb(let data): data.username
        case .webdav(let data): data.username
        }
    }

    /// What the server is called where the user sees it: the SMB host, or the WebDAV address's
    /// host.
    public var host: String {
        switch self {
        case .smb(let data): data.host
        case .webdav(let data): data.address.host() ?? data.address.absoluteString
        }
    }
}

/// Discriminated source kind for a persisted server. Each case's encoded shape is what earlier
/// builds wrote, so a case is never renamed.
public enum PersistedServerKind: Sendable, Hashable, Codable {
    case jellyfin(JellyfinServerData)
    case smb(SMBServerData)
    case webdav(WebDAVServerData)

    /// nil for a Jellyfin server.
    public var fileServer: FileServerData? {
        switch self {
        case .jellyfin: nil
        case .smb(let data): .smb(data)
        case .webdav(let data): .webdav(data)
        }
    }

    init(_ fileServer: FileServerData) {
        switch fileServer {
        case .smb(let data): self = .smb(data)
        case .webdav(let data): self = .webdav(data)
        }
    }
}

/// What `ServerStore` writes to `UserDefaults` per configured server.
public struct PersistedServer: Sendable, Hashable, Codable, Identifiable {
    public let id: ServerID
    public let kind: PersistedServerKind

    public init(id: ServerID, kind: PersistedServerKind) {
        self.id = id
        self.kind = kind
    }
}
