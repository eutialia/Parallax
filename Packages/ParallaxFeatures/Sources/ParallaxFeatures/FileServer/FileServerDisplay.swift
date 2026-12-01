import Foundation
import ParallaxFileBrowse
import ParallaxJellyfin

/// The words and glyph a saved file server is shown with, one source for every screen.
nonisolated extension FileServerData {
    /// What the server is called in settings: the SMB host, or the WebDAV address without its
    /// scheme, so two folders served from one host read apart.
    public var displayName: String {
        switch self {
        case .smb(let data):
            return data.host
        case .webdav(let data):
            guard let host = data.address.host() else { return data.address.absoluteString }
            let port = data.address.port.map { ":\($0)" } ?? ""
            let path = data.address.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return path.isEmpty ? host + port : "\(host)\(port)/\(path)"
        }
    }

    /// The settings row's meta line: "SMB · 1 share", "WebDAV · 3 folders".
    public var meta: String {
        "\(kindName) · \(shares.count == 1 ? "1 \(shareNoun)" : "\(shares.count) \(shareNoun)s")"
    }

    public var kindName: String {
        switch self {
        case .smb: "SMB"
        case .webdav: "WebDAV"
        }
    }

    /// What one picked library is on this server: an SMB share, a WebDAV folder.
    public var shareNoun: String {
        switch self {
        case .smb: "share"
        case .webdav: "folder"
        }
    }

    public var sharesTitle: String {
        switch self {
        case .smb: "Shares"
        case .webdav: "Folders"
        }
    }

    /// The address as the user would type it.
    public var addressText: String {
        switch self {
        case .smb(let data): "smb://\(data.host)"
        case .webdav(let data): data.address.absoluteString
        }
    }

    /// The account it signs in as, or "Guest".
    public var accountText: String { username.isEmpty ? "Guest" : username }

    public var systemImage: String {
        switch self {
        case .smb: "externaldrive.badge.wifi"
        case .webdav: Self.webDAVSystemImage
        }
    }

    public static let webDAVSystemImage = "globe"
}

/// One share or folder in a picker: what its row says, and whether it is picked.
public nonisolated struct ShareRow: Hashable, Identifiable, Sendable {
    public let name: String
    /// The server's comment for the share, or why it is unavailable.
    public let subtitle: String?
    public let isSelected: Bool
    /// Picked, but the server no longer offers it. Switching it off drops its library.
    public let isUnavailable: Bool

    public var id: String { name }

    public init(name: String, subtitle: String?, isSelected: Bool, isUnavailable: Bool) {
        self.name = name
        self.subtitle = subtitle
        self.isSelected = isSelected
        self.isUnavailable = isUnavailable
    }

    public var accessibilityValue: String {
        isUnavailable ? "Unavailable" : isSelected ? "Enabled" : "Disabled"
    }

    /// `live` in its order, each picked when it is in `picked`, then every picked name the server
    /// no longer offers, by name.
    nonisolated static func rows(live: [OfferedShare], picked: Set<String>) -> [ShareRow] {
        live.map {
            ShareRow(name: $0.name, subtitle: $0.comment.isEmpty ? nil : $0.comment,
                     isSelected: picked.contains($0.name), isUnavailable: false)
        } + picked.subtracting(live.map(\.name)).sorted().map {
            ShareRow(name: $0, subtitle: "Unavailable on server", isSelected: true, isUnavailable: true)
        }
    }

    /// The picker's confirm button: "Add Shares", "Add 1 Share", "Add 3 Folders".
    nonisolated static func addTitle(picked: Int, noun: String) -> String {
        switch picked {
        case 0: "Add \(noun.capitalized)s"
        case 1: "Add 1 \(noun.capitalized)"
        default: "Add \(picked) \(noun.capitalized)s"
        }
    }

    /// Server shares in the order every picker lists them: by name.
    nonisolated static func byName(_ shares: [OfferedShare]) -> [OfferedShare] {
        shares.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }
}
