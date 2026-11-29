import Foundation
import ParallaxJellyfin

/// Display formatting for a persisted file server, kept app-side (like `Session+Display`) so the
/// package model stays presentation-free. One source of truth for the words and glyph each kind
/// of server is shown with.
extension FileServerData {
    /// The settings root row's meta line: "SMB · 1 share", "WebDAV · 3 folders".
    var meta: String {
        "\(kindName) · \(Self.count(shares.count, shareNoun))"
    }

    var kindName: String {
        switch self {
        case .smb: "SMB"
        case .webdav: "WebDAV"
        }
    }

    /// What one picked library is on this server: an SMB share, a WebDAV folder.
    var shareNoun: String {
        switch self {
        case .smb: "share"
        case .webdav: "folder"
        }
    }

    var sharesTitle: String {
        switch self {
        case .smb: "Shares"
        case .webdav: "Folders"
        }
    }

    /// The address as the user would type it.
    var addressText: String {
        switch self {
        case .smb(let data): "smb://\(data.host)"
        case .webdav(let data): data.address.absoluteString
        }
    }

    var systemImage: String {
        switch self {
        case .smb: "externaldrive.badge.wifi"
        case .webdav: Self.webDAVSystemImage
        }
    }

    static let webDAVSystemImage = "globe"

    private static func count(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }
}
