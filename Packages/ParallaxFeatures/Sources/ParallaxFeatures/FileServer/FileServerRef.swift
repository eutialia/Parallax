import ParallaxFileBrowse
import ParallaxJellyfin

/// Identity and connection facts for a configured file server, SMB or WebDAV. Mirrors how
/// `.jellyfin(Session)` carries everything a Jellyfin source needs, minus the password, which is
/// read from the Keychain (slot `token-<id>`) at connect time.
public nonisolated struct FileServerRef: Hashable, Sendable {
    public let id: ServerID
    public let data: FileServerData

    public init(id: ServerID, data: FileServerData) {
        self.id = id
        self.data = data
    }
}

/// The app's file servers, of both kinds. The one place a server's stored facts and its password
/// become an SMB or a WebDAV sign-in, so no call site transposes the interchangeable strings.
public nonisolated struct FileShares: Sendable {
    public let smb: SMBConnections
    public let webDAV: WebDAVConnections

    public init(smb: SMBConnections, webDAV: WebDAVConnections) {
        self.smb = smb
        self.webDAV = webDAV
    }

    /// One share or picked folder of `server`, signed in to with `password`.
    public func share(_ server: FileServerData, _ name: String, password: String) -> any FileShare {
        switch server {
        case .smb(let data):
            smb.share(Self.credentials(data, password: password), name)
        case .webdav(let data):
            webDAV.share(Self.account(data, password: password), folder: name)
        }
    }

    /// What `server` offers to pick: its shares, or the folders at its address.
    public func offered(_ server: FileServerData, password: String) async throws -> [OfferedShare] {
        switch server {
        case .smb(let data):
            try await smb.shares(Self.credentials(data, password: password))
        case .webdav(let data):
            try await webDAV.folders(Self.account(data, password: password)).map { OfferedShare(name: $0, comment: "") }
        }
    }

    private static func credentials(_ data: SMBServerData, password: String) -> SMBCredentials {
        SMBCredentials(host: data.host, username: data.username, password: password, domain: data.domain)
    }

    private static func account(_ data: WebDAVServerData, password: String) -> WebDAVAccount {
        WebDAVAccount(address: data.address, username: data.username, password: password)
    }
}
