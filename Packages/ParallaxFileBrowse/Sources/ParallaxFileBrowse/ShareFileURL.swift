import Foundation

/// A file on a share as a URL, for the player, which names every subtitle by one. The scheme is
/// the app's own and the URL carries no host and no credentials: whoever fetches it opens the
/// file through the share it came from.
///
/// Each component is percent-encoded, so a `#` or `?` in a real filename is not read as a
/// fragment or a query.
public enum ShareFileURL {
    public static let scheme = "parallax-share"

    /// - Parameters:
    ///   - share: the share's name.
    ///   - path: share-relative, with `/` separators; empty is the share's root.
    public static func make(share: String, path: String) -> URL {
        let allowed = CharacterSet.urlPathAllowed
        let encShare = encoded(share, allowing: allowed)
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encPath = encoded(trimmedPath, allowing: allowed)
        let tail = encPath.isEmpty ? encShare : "\(encShare)/\(encPath)"
        return URL(string: "\(scheme):///\(tail)")!
    }

    /// `addingPercentEncoding` fails only for a string the encoding cannot represent, which a
    /// Swift `String` over UTF-8 never is.
    private static func encoded(_ component: String, allowing allowed: CharacterSet) -> String {
        component.addingPercentEncoding(withAllowedCharacters: allowed) ?? component
    }

    /// The share and path `make` was given. nil for a URL of another scheme or with no share.
    public static func parse(_ url: URL) -> (share: String, path: String)? {
        guard url.scheme == scheme else { return nil }
        let segments = url.pathComponents.filter { $0 != "/" }
        guard let share = segments.first else { return nil }
        return (share, segments.dropFirst().joined(separator: "/"))
    }
}
