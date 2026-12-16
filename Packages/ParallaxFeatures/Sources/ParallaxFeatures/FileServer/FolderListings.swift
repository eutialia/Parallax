import Observation
import ParallaxFileBrowse

/// What the app remembers of each share folder until it quits, keyed by server, share and path:
/// the sort chosen there and its last listing, which a film played from it takes its list from.
@Observable
@MainActor
final class FolderListings {
    private var sorts: [FileBrowsePath: BrowseSort] = [:]
    private var listings: [FileBrowsePath: BrowseListing] = [:]

    /// The sort last chosen in `folder`, else the default.
    func sort(of folder: FileBrowsePath) -> BrowseSort {
        sorts[folder] ?? .default
    }

    func choose(_ sort: BrowseSort, for folder: FileBrowsePath) {
        sorts[folder] = sort
    }

    func listing(of folder: FileBrowsePath) -> BrowseListing? {
        listings[folder]
    }

    func store(_ listing: BrowseListing, for folder: FileBrowsePath) {
        listings[folder] = listing
    }
}
