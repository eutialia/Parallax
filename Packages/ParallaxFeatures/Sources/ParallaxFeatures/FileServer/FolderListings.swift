import ParallaxFileBrowse

/// What the app remembers of each share folder until it quits, keyed by server, share and path.
@MainActor
final class FolderListings {
    private var sorts: [FileBrowsePath: BrowseSort] = [:]

    /// The sort last chosen in `folder`, else the default.
    func sort(of folder: FileBrowsePath) -> BrowseSort {
        sorts[folder] ?? .default
    }

    func choose(_ sort: BrowseSort, for folder: FileBrowsePath) {
        sorts[folder] = sort
    }
}
