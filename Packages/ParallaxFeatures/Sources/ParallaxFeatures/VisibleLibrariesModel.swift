import Foundation
import Observation
import ParallaxCore
import ParallaxJellyfin

/// The "Visible Libraries" picker's state: a Jellyfin server's libraries and which of them the user
/// has hidden. The hidden set persists per server (`ServerStore.setHiddenCollectionIDs`) and bumps
/// the router's library revision, so the merged library at every nav root drops hidden libraries live.
@Observable
@MainActor
public final class VisibleLibrariesModel {
    /// One library on the picker: checked when it shows in the library list.
    public struct Row: Identifiable, Equatable, Sendable {
        public let collection: MediaCollection
        public let isVisible: Bool

        public var id: CollectionID { collection.id }
        public var title: String { collection.name }
        public var symbolName: String { collection.collectionType.symbolName }
        public var accessibilityValue: String { isVisible ? "Visible" : "Hidden" }
    }

    public enum Phase: Equatable, Sendable {
        case loading
        case failed(String)
        case empty
        case rows([Row])
    }

    public static let title = "Visible Libraries"
    public static let failureTitle = "Couldn’t Load Libraries"
    public static let emptyTitle = "No Libraries"
    public static let emptyMessage = "This server has no libraries."
    public static let footer = "Hidden libraries won’t appear in your library list."

    private var collections: [MediaCollection] = []
    private var hidden: Set<String> = []
    private var isLoading = true
    private var loadError: String?

    public var phase: Phase {
        if isLoading { return .loading }
        if let loadError { return .failed(loadError) }
        if collections.isEmpty { return .empty }
        return .rows(collections.map { Row(collection: $0, isVisible: !hidden.contains($0.id.rawValue)) })
    }

    private let session: Session
    private let app: AppModel

    public init(session: Session, app: AppModel) {
        self.session = session
        self.app = app
    }

    public func load() async {
        isLoading = true
        loadError = nil
        hidden = await app.services.serverStore.hiddenCollectionIDs(for: session.id)
        do {
            collections = try await app.services.jellyfinLibraryRepoFactory(session).collections()
        } catch {
            loadError = "Couldn’t load this server’s libraries."
        }
        isLoading = false
    }

    public func toggle(_ collection: MediaCollection) async {
        let id = collection.id.rawValue
        let wasHidden = hidden.contains(id)
        if wasHidden { hidden.remove(id) } else { hidden.insert(id) }
        do {
            try await app.services.serverStore.setHiddenCollectionIDs(hidden, for: session.id)
            // Rebuild the merged library wherever it's shown, so the change is immediate.
            app.router.bumpLibraryRevision()
        } catch {
            // Persist failed — revert the optimistic toggle so the checkmark matches what's stored,
            // and DON'T bump the revision (the roots would re-read the unchanged set and diverge from
            // this screen). The reverted checkmark is the feedback that the change didn't take.
            if wasHidden { hidden.insert(id) } else { hidden.remove(id) }
        }
    }
}
