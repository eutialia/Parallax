import SwiftUI
import ParallaxCore
import ParallaxFeatures

/// File-server grid cell: the same chrome as the Jellyfin `MediaTile`, but what it shows resolves
/// lazily — `FileBrowseViewModel.tile(for:)` reads the file's thumbnail (generated + cached on first
/// appearance by `MediaArtworkProvider`, since a file-server file carries no server poster) and how
/// far it has been watched. Until then it shows the listing's name and size over the same gray
/// placeholder as a missing Jellyfin poster.
///
/// The `.task(id:)` starts when the cell scrolls into the `LazyVGrid` and is cancelled on scroll-off
/// or item-identity change — that cancellation abandons this tile's AWAIT of the shared,
/// provider-owned generation and withdraws the key's visible-priority claim in the gate (so tiles
/// still on screen are served first). The folder level still claims the key, so the work a
/// scrolled-past tile kicked off still finishes and lands in the cache for the next appearance,
/// unless the bounded prefetch backlog evicts it first; leaving the folder withdraws it. A new
/// `revision` (a player session ended) reads the tile again.
struct FileThumbnailTile: View {
    let item: Item
    let revision: Int
    let load: @MainActor (Item) async -> FileTile
    /// What the tile reads until `load` returns.
    var listed: @MainActor (Item) -> FileTile = FileTile.init(listed:)
    /// 16:9 by default — a file-server tile is a video frame-grab, which reads naturally wide. The grid
    /// passes the source-derived shape so the tile, its column count, and the cached thumbnail's
    /// crop all agree (a 16:9 frame forced into a 2:3 box overflowed and stole the cell's taps).
    var aspectRatio: CGFloat = MediaImage.landscape

    @State private var tile: FileTile?

    private struct LoadID: Hashable {
        let item: ItemID
        let revision: Int
    }

    private var loadID: LoadID { LoadID(item: item.id, revision: revision) }

    var body: some View {
        // The contained MediaTile (single view): the modifiers below must stay single-target — the
        // lockup form is Group-transparent on tvOS, so `.task` would fetch the frame-grab twice and
        // `contentShape` would split the hit region. A tvOS `.borderless` button label wanting the
        // native caption nudge uses `lockup()` below instead, which keeps the task on the thumbnail
        // sibling only.
        mediaTile(tile ?? listed(item))
        // Pin the enclosing Button's hit region. The load-bearing half of the tap fix is
        // `allowsHitTesting(false)` on the artwork in `MediaImage` (a 16:9 frame aspect-fills a 2:3
        // box and overflows; left interactive that overflow stole taps from the Button and
        // neighbouring cells). This `contentShape` pins the tappable area to the laid-out tile —
        // here the whole VStack (thumbnail + metadata row), so the filename row is tappable too, not
        // just the artwork (unlike LibraryCard/FavoritesCard, which wrap a single artwork rect).
        .contentShape(.rect(cornerRadius: Radius.tile))
        .task(id: loadID) {
            let loaded = await load(item)
            // A load the next revision replaced must not land over that revision's.
            guard !Task.isCancelled else { return }
            tile = loaded
        }
    }

    /// The `.borderless` button-label form: on tvOS the thumbnail and metadata row resolve as
    /// SIBLING label children, so the native lockup slides the filename clear of the lifted
    /// artwork (the same fix the search episode tiles got — a contained VStack suppresses the
    /// nudge and the focused frame lands on the text). iOS resolves to the contained form above.
    /// Use ONLY as a Button label (tuple-transparent on tvOS; see `MediaTile.lockup()`).
    func lockup() -> Lockup { Lockup(cell: self) }

    struct Lockup: View {
        let cell: FileThumbnailTile
        /// The lockup owns its OWN tile state: the contained tile's `@State` belongs to a view
        /// that is never installed on this path, and the load must ride the thumbnail sibling
        /// (via `MediaTile.lockup(thumbnailTaskID:thumbnailTask:)`), not the tuple.
        @State private var tile: FileTile?

        var body: some View {
            #if os(tvOS)
            cell.mediaTile(tile ?? cell.listed(cell.item)).lockup(thumbnailTaskID: cell.loadID) {
                let loaded = await cell.load(cell.item)
                guard !Task.isCancelled else { return }
                tile = loaded
            }
            #else
            cell
            #endif
        }
    }

    /// The tile content for a given tile state — shared by the contained body (which feeds its
    /// own `@State`) and the tvOS `Lockup` (which feeds its sibling-loaded state).
    fileprivate func mediaTile(_ tile: FileTile) -> MediaTile {
        MediaTile(
            text: tile.text,
            artwork: tile.artwork,
            watched: tile.badge,
            aspectRatio: aspectRatio,
            maxImageWidth: 600
        )
    }
}
