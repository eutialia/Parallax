import SwiftUI
import ParallaxCore
import ParallaxFeatures

/// The destination view for a `LibraryEntry`, branching by source: a file-server share opens the folder
/// browser (`FileBrowseView` at the share root), a Jellyfin collection opens the poster grid. The ONE
/// place this branch lives — shared by the iPhone card list's drill-down (`fileLibraryDestination`)
/// and the iPad/tvOS sidebar tabs (`RootTabView` / `FocusRootView`), so they can't dispatch a source
/// two ways. It's also why every list pushes a `LibraryEntry` rather than a bare `MediaCollection`:
/// the entry carries WHICH server the collection came from, which a multi-server list can't infer.
@ViewBuilder
func libraryEntryDestination(for entry: LibraryEntry) -> some View {
    switch entry.source {
    case .fileServer(let ref):
        // `.fileBrowseDestination()`: the ONE `FileBrowsePath` registration for whichever stack this
        // share root lands in (RootTabView/FocusRootView's per-library tab, or here again as a
        // pushed `LibraryEntry` destination for the iPhone card list) — see its doc comment.
        FileBrowseView(path: FileBrowsePath(ref: ref, share: entry.collection.name, path: ""))
            .fileBrowseDestination()
    case .jellyfin(let session):
        // Title is owned by the grid (from the collection) so the iPhone card-list drill-down and
        // the direct sidebar tab show it identically.
        LibraryGridView(collection: entry.collection, session: session)
    }
}

extension View {
    /// The `LibraryEntry` drill-down destination for screens that push entries as navigation values
    /// (the iPhone card list). A distinct value type from the Jellyfin `MediaCollection` destination
    /// used inside the grids, so the two never collide.
    func fileLibraryDestination() -> some View {
        // Wrapped HERE, not in `libraryEntryDestination` — that builder also serves the tvOS tab
        // ROOTS, where hiding the sidebar would kill the tab chrome at rest. Every PUSHED entry
        // must drop it (see `tvHidesTabSidebar()`); today this path is iPhone/iPad-only, so the
        // wrap is inert future-proofing for a tvOS list.
        navigationDestination(for: LibraryEntry.self) { libraryEntryDestination(for: $0).tvHidesTabSidebar() }
    }
}
