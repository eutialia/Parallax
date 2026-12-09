import Foundation
import OSLog
import ParallaxCore

/// The media of one share, a folder level at a time: what the browse grid shows and the ids its
/// items are played by.
public struct FileSource: Sendable {

    private static let logger = Log.custom(category: "FileSource")

    // Extensions the browser shows as media: an ALLOWLIST (not a blocklist), so non-media
    // siblings and temp-suffix partials (.part/.crdownload/.!qB/.aria2) never reach the grid.
    // Whether a listed file plays is decided at playback by the probe, not here.
    private static let mediaExtensions: Set<String> = [
        "mkv", "webm",
        "mp4", "m4v", "mov", "3gp",
        "ts", "m2ts", "mts",
        "mpg", "mpeg", "m2v", "vob",
        "avi", "divx",
        "wmv", "asf",
        "flv",
        "rmvb", "rm",
        "ogv", "ogm",
    ]

    private let share: any FileShare

    public init(share: any FileShare) {
        self.share = share
    }

    /// True for a non-directory entry whose extension is a recognised playable media type.
    /// Deliberately size-AGNOSTIC: the zero-byte exclusion is a grid/playability concern applied
    /// in `browse`, not here. The subtitle resolver's lonely-video count reuses this predicate,
    /// and counting a zero-byte stub as a present video is the SAFE behaviour there — it keeps the
    /// loose cross-attach fallback OFF (a stub beside one real video reads as two videos, not one),
    /// rather than letting a grid concern silently flip subtitle matching. Shared so the count and
    /// `browse` agree on "is this a media-typed file".
    static func isMediaFile(_ entry: FileEntry) -> Bool {
        guard !entry.isDirectory else { return false }
        return mediaExtensions.contains((entry.name as NSString).pathExtension.lowercased())
    }

    // MARK: - ItemID codec (public statics, shared by browse path + playback resolver)

    /// Encodes share + share-relative path into a stable `ItemID`.
    /// Format: `"<share>:<path>"`, with `%` and `:` in the share written `%25` and `%3A`, so the
    /// first colon always ends the share. An SMB share name has no colon, so its ids are what they
    /// were before WebDAV; a WebDAV folder name can have one.
    public static func itemID(share: String, path: String) -> ItemID {
        let escaped = share.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: ":", with: "%3A")
        return ItemID(rawValue: "\(escaped):\(path)")
    }

    /// Decodes an `ItemID` produced by `itemID(share:path:)`.
    /// Returns `nil` if the value has no colon (foreign / malformed ID), if the share portion is
    /// empty (e.g. `":Movies/Film.mkv"` — no share to anchor a URL on), or if the path portion is
    /// empty (e.g. `"Media:"`) — none of these is playable.
    public static func decodeItemID(_ id: ItemID) -> (share: String, path: String)? {
        guard let colon = id.rawValue.firstIndex(of: ":") else { return nil }
        let share = unescapedShare(id.rawValue[..<colon])
        let path = String(id.rawValue[id.rawValue.index(after: colon)...])
        guard !share.isEmpty, !path.isEmpty else { return nil }
        return (share, path)
    }

    /// Undoes only the two escapes `itemID` writes, left to right.
    private static func unescapedShare(_ escaped: Substring) -> String {
        var share = ""
        var rest = escaped
        while let percent = rest.firstIndex(of: "%") {
            share += rest[..<percent]
            let code = rest[percent...].prefix(3)
            switch code {
            case "%25": share += "%"
            case "%3A": share += ":"
            default: share += code
            }
            rest = rest[code.endIndex...]
        }
        return share + rest
    }

    // MARK: - Entry → Item mapping

    /// Maps a single `FileEntry` to an `Item`, embedding the full share-relative path in
    /// the `ItemID`. `dirPath` is the directory being listed; when empty the entry is at the root.
    public static func item(from entry: FileEntry, share: String, in dirPath: String) -> Item {
        let path = dirPath.isEmpty ? entry.name : "\(dirPath)/\(entry.name)"
        let title = (entry.name as NSString).deletingPathExtension
        let movie = Movie(
            id: itemID(share: share, path: path),
            title: title,
            overview: nil,
            year: nil,
            runtime: nil,
            communityRating: nil,
            officialRating: nil,
            genres: [],
            primaryTag: nil,
            backdropTags: [],
            logoTag: nil,
            thumbTag: nil,
            dateAdded: entry.modifiedAt,
            userData: UserItemData(played: false, playbackPositionTicks: 0, playCount: 0, isFavorite: false),
            width: nil,
            height: nil,
            videoRangeType: nil,
            hasSubtitles: false,
            size: entry.size
        )
        return .movie(movie)
    }

    // MARK: - Error mapping

    /// Maps a failed listing to a typed `AppError` and logs it. Only share and path are logged,
    /// never credentials.
    public static func mapListError(_ error: Error, share: String, path: String) -> AppError {
        let ns = error as NSError
        logger.error("List failed [share=\(share, privacy: .public) path=\(path, privacy: .public)]: \(ns.domain, privacy: .public)#\(ns.code) — \(ns.localizedDescription, privacy: .public)")
        return classify(error)
    }

    /// Maps a file read or stat failure to a typed `AppError`, classified as `mapListError` does.
    public static func mapReadError(_ error: Error, share: String, path: String) -> AppError {
        let ns = error as NSError
        logger.error("Read failed [share=\(share, privacy: .public) path=\(path, privacy: .public)]: \(ns.domain, privacy: .public)#\(ns.code) — \(ns.localizedDescription, privacy: .public)")
        return classify(error)
    }

    /// Maps a share-enumeration (`listShares()`) failure to a typed `AppError` — same
    /// classification as `mapListError`, logged per host since no share is in play yet.
    public static func mapShareListError(_ error: Error, host: String) -> AppError {
        let ns = error as NSError
        logger.error("Share list failed [host=\(host, privacy: .public)]: \(ns.domain, privacy: .public)#\(ns.code) — \(ns.localizedDescription, privacy: .public)")
        return classify(error)
    }

    /// What the user is told for a failed request. A refusal the app has no words for reads as a
    /// lost connection, as does anything that is not a share's failure.
    private static func classify(_ error: Error) -> AppError {
        switch error as? FileShareError {
        case .signInRefused: .auth(.invalidCredentials)
        case .permissionDenied: .source(.permissionDenied)
        case .notFound: .source(.notFound)
        case .cannotSeek: .source(.cannotSeek)
        case .untrustedCertificate: .source(.untrustedCertificate)
        case .notWebDAV: .source(.notWebDAV)
        case .unsupportedSignIn(let scheme): .source(.unsupportedSignIn(scheme: scheme))
        case .connectionLost, .timedOut, .refused, nil: .source(.connectionLost)
        }
    }

    // MARK: - browse

    /// One directory level at `path`, partitioned into
    /// subfolders and media (mapped to `Item`), each ordered by `sort`. Folders are kept in their
    /// own array so they ALWAYS render above media regardless of `sort`; the sort only orders within
    /// each group. Non-media files are excluded, and so are zero-byte stubs (an interrupted
    /// download's freshly-created placeholder can't play). A sparse/truncated file with a full logical
    /// size still passes; it leaves no listing-visible trace and is handled downstream by the
    /// thumbnail negative cache. No recursion.
    public func browse(in path: String, sort: BrowseSort = .default) async throws -> BrowseListing {
        let entries = try await share.list(path)
        let sort = sort.applied(to: entries)
        let folders = sort.sorted(entries.filter(\.isDirectory))
        // Keep the sorted media ENTRIES so sidecar matching can read each file's real name; the
        // `Item`s are mapped from them below and stay index-aligned.
        let mediaEntries = sort.sorted(entries.filter { Self.isMediaFile($0) && $0.size > 0 })
        let media = mediaEntries.map { Self.item(from: $0, share: share.name, in: path) }

        // Sidecar artwork, computed from the SAME single listing pass (no extra I/O). Only the image
        // siblings of THIS directory are candidates — `ArtworkSidecarMatcher` is strict (exact stem,
        // optional `-thumb`/`-poster`), so a `folder.jpg` with no same-stemmed video never attaches.
        // Keyed by the item's `ItemID` so the browse view/thumbnail provider can look up a match
        // without re-deriving the path.
        let imageEntries = entries.filter { !$0.isDirectory && ArtworkSidecarMatcher.isImageFile(name: $0.name) }
        var artwork: [ItemID: FileEntry] = [:]
        if !imageEntries.isEmpty {
            // One index per listing; each video then matches in O(1) instead of rescanning the
            // image names (a flat dump directory can hold thousands of each).
            let index = ArtworkSidecarMatcher.Index(imageNames: imageEntries.map(\.name))
            let imageByName = Dictionary(imageEntries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            for (entry, item) in zip(mediaEntries, media) {
                if let matchName = ArtworkSidecarMatcher.match(videoName: entry.name, in: index),
                   let imageEntry = imageByName[matchName] {
                    artwork[item.id] = imageEntry
                }
            }
        }
        return BrowseListing(folders: folders, media: media, artwork: artwork, entries: entries, sort: sort)
    }
}

// MARK: - BrowseListing

/// A single directory listing partitioned into subfolders and playable media items, plus the
/// strict sidecar-image match (if any) for each media item.
public struct BrowseListing: Sendable {
    public let folders: [FileEntry]
    public let media: [Item]
    /// Per-item sidecar artwork: the sibling image entry (`<stem>-thumb`/`-poster`/`.<ext>`) matched
    /// for a media item, keyed by its `ItemID`. Only matched items appear — a miss means "no strict
    /// sidecar; fall back to a frame-grab". Carries name + size so the thumbnail provider can build
    /// the share-relative path and gate on file size without a second listing.
    public let artwork: [ItemID: FileEntry]
    /// The raw entries returned by `share.list` for this directory, including non-media siblings
    /// (subtitles, zero-byte stubs) so opening a browsed video matches sidecar subtitles in memory
    /// without listing the folder a second time.
    public let entries: [FileEntry]
    /// The sort the listing is ordered by, which can differ from the one asked for
    /// (`BrowseSort.applied(to:)`).
    public let sort: BrowseSort
    public init(
        folders: [FileEntry],
        media: [Item],
        artwork: [ItemID: FileEntry] = [:],
        entries: [FileEntry] = [],
        sort: BrowseSort = .default
    ) {
        self.folders = folders
        self.media = media
        self.artwork = artwork
        self.entries = entries
        self.sort = sort
    }
}
