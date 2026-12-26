/// One tab of a navigation root.
public nonisolated enum AppTab: Hashable, Sendable {
    case home, library, search, settings
    case collection(LibraryRef)
    /// The cross-library Favorites grid: a virtual library, not a server collection.
    case favorites

    /// Tabs the sidebar's Libraries section lists.
    public var isLibrary: Bool {
        switch self {
        case .collection, .favorites: true
        case .home, .library, .search, .settings: false
        }
    }

    /// Home, if this tab is a library no longer in `entries`, or Favorites or Search once `tabs` has
    /// none, so a root never sits on a gone tab.
    public func snappedIfStale(against entries: [LibraryEntry], tabs: RootTabs) -> AppTab {
        let isGone = switch self {
        case .collection(let ref): !entries.contains { $0.id == ref }
        case .favorites: !tabs.showsFavorites
        case .search: !tabs.showsSearch
        case .home, .library, .settings: false
        }
        return isGone ? .home : self
    }

    /// The tab to keep when the root crosses between the sidebar and the compact tab bar. Library and
    /// Settings exist only as compact tabs, and the per-library tabs only in the sidebar.
    public func snapped(toSidebar isSidebar: Bool) -> AppTab {
        if isSidebar { return self == .settings || self == .library ? .home : self }
        if case .collection = self { return .library }
        return self
    }
}

/// Which tabs a navigation root offers, for the layout it draws.
public nonisolated struct RootTabs: Equatable, Sendable {
    public enum Layout: Sendable {
        /// iPhone, and iPad at compact width: a bottom tab bar.
        case compact
        /// iPad at regular width: the sidebar, with Settings in its footer.
        case sidebar
        /// Apple TV: the sidebar, with Settings as a tab.
        case tv
    }

    /// The iPhone's card-list browser. The sidebar's library tabs are the browser elsewhere.
    public let showsLibrary: Bool
    /// Search is Jellyfin-backed: a file server has no index to search.
    public let showsSearch: Bool
    /// Favorites are a Jellyfin concept, listed top-level because they span servers.
    public let showsFavorites: Bool
    /// A bottom tab bar always shows Favorites. The sidebar's collapsed bar shows it only as the
    /// last library opened (`RootTabSelection.showsInTabBar`).
    public let pinsFavoritesInTabBar: Bool
    public let showsSettings: Bool
    /// One titled section of library tabs per server.
    public let showsLibrarySections: Bool

    public init(layout: Layout, hasSearchableSource: Bool, hasJellyfinSource: Bool) {
        showsLibrary = layout == .compact
        showsSearch = hasSearchableSource
        showsFavorites = hasJellyfinSource
        pinsFavoritesInTabBar = layout == .compact
        showsSettings = layout != .sidebar
        showsLibrarySections = layout != .compact
    }

    public static let homeTitle = "Home"
    public static let libraryTitle = "Library"
    public static let favoritesTitle = "Favorites"
    public static let settingsTitle = "Settings"
}

/// The tab a root has selected, and the library last opened from its sidebar: the one library the
/// collapsed iPad tab bar shows, Apple Music style. In memory only.
public nonisolated struct RootTabSelection: Equatable, Sendable {
    public private(set) var selected: AppTab = .home
    public private(set) var lastVisitedLibrary: AppTab?

    public init() {}

    /// Records the last library in the same write as the selection, so the collapsed bar gains the
    /// library on the frame the selection lands rather than one later.
    public mutating func select(_ tab: AppTab) {
        selected = tab
        if tab.isLibrary { lastVisitedLibrary = tab }
    }

    public mutating func snapIfStale(against entries: [LibraryEntry], tabs: RootTabs) {
        selected = selected.snappedIfStale(against: entries, tabs: tabs)
    }

    public mutating func crossLayout(toSidebar isSidebar: Bool) {
        selected = selected.snapped(toSidebar: isSidebar)
    }

    /// Whether `tab`, a library, shows in the collapsed tab bar.
    public func showsInTabBar(_ tab: AppTab) -> Bool { tab == lastVisitedLibrary }
}

extension AppModel {
    public func rootTabs(layout: RootTabs.Layout) -> RootTabs {
        RootTabs(layout: layout, hasSearchableSource: router.hasSearchableSource, hasJellyfinSource: libraries.hasJellyfinSource)
    }
}
