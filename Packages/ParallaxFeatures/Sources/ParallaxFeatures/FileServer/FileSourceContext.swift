import Foundation
import ParallaxCore
import ParallaxJellyfin
import ParallaxFileBrowse

/// The connection facts for one browsed file-server item: the share it lives on, the share-relative
/// path and the password.
///
/// `password` is the secret. This is a transient assembly result, never logged or written
/// anywhere. It exists so the playback resolver and the thumbnail provider build file-server
/// credentials at exactly one site.
struct FileSourceContext: Sendable {
    /// The share the item lives on, decoded from its `ItemID` (the server can host many shares).
    /// Callers that open their own connection (the subtitle lister) need it to build URLs.
    let share: String
    /// Share-relative path, e.g. `"Movies/Film.mkv"`.
    let path: String
    /// The Keychain password, for callers that open their own connection (the subtitle lister).
    let password: String

    /// This item's share, signed in to as `ref`.
    nonisolated func share(_ ref: FileServerRef, on connections: FileShares) -> any FileShare {
        connections.share(ref.data, share, password: password)
    }
}

/// Assembles an `FileSourceContext` from a browsed `Item` + its owning server.
///
/// Decodes the share and share-relative path back out of the `ItemID` and reads the password
/// from the Keychain (slot `token-<id>`). Shared by `FilePlaybackResolver` (playback) and
/// `MediaArtworkProvider` (thumbnails) so credential assembly lives in one place.
enum FileSourceResolver {
    /// The share + share-relative path encoded in the item's ID — decoded with NO Keychain read, so
    /// a caller can build a cache key and check caches before paying for credential assembly. Returns
    /// nil if the ItemID wasn't minted by `FileSource` (no colon / empty share or path).
    ///
    /// `nonisolated` because it is pure: the app target's default `@MainActor` inference would
    /// otherwise put a main-actor hop between the thumbnail actor and its own cache key.
    nonisolated static func shareAndPath(for item: Item) -> (share: String, path: String)? {
        FileSource.decodeItemID(item.id)
    }

    /// - Throws: `AppError.source(.notFound)` if the `ItemID` wasn't minted by `FileSource`;
    ///   `AppError.auth(.credentialUnavailable)` if the saved password's Keychain slot is lost —
    ///   never degraded into an empty-password connection.
    static func context(
        for item: Item,
        ref: FileServerRef,
        serverStore: ServerStore
    ) async throws -> FileSourceContext {
        // The share rides in the ItemID (the server can host many shares), so derive it here
        // rather than from `ref` — `FileServerRef` no longer carries a single share/root.
        guard let (share, path) = FileSource.decodeItemID(item.id) else {
            throw AppError.source(.notFound)
        }
        let password = try await serverStore.fileServerPassword(for: ref.id)
        return FileSourceContext(share: share, path: path, password: password)
    }
}
