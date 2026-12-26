import Foundation
import Observation
import os
import ParallaxCore
import ParallaxJellyfin

@Observable
@MainActor
public final class LibraryGridViewModel {
    public enum LoadState: Equatable {
        case idle, loading, loaded, failed(String)
    }

    /// A sort/filter refetch over items already on screen.
    private enum Refresh {
        case idle
        /// In flight with the stale items still shown.
        case reloading
        /// The refetch failed with stale items still visible: a non-blocking error.
        case failed(String)
    }

    public private(set) var state: LoadState = .idle
    public private(set) var items: [Item] = []
    public private(set) var isLoadingMore: Bool = false
    private var refresh = Refresh.idle
    /// True while a sort/filter change is in flight but stale items are still shown.
    public var isRefreshing: Bool { if case .reloading = refresh { true } else { false } }
    /// Non-blocking error when a sort/filter refresh fails but stale items remain visible.
    public var refreshErrorMessage: String? { if case .failed(let message) = refresh { message } else { nil } }
    public private(set) var availableGenres: [String] = []
    /// True while the genre list is in flight on first load — drives the placeholder
    /// row so the grid below doesn't shift when genres arrive.
    public private(set) var isLoadingGenres: Bool = false

    /// What the grid's screen shows.
    public enum Phase: Equatable {
        /// The full-screen placeholder of the very first load, while the genres are still in
        /// flight. A later sort or genre change keeps the controls on screen instead.
        case placeholder
        case failed(title: String, message: String)
        /// Loaded, and nothing in it.
        case empty(title: String, message: String)
        /// The grid. `awaitingFirstPage` while a reload with no items to keep is in flight.
        case grid(awaitingFirstPage: Bool)
    }

    public var phase: Phase {
        guard items.isEmpty else { return .grid(awaitingFirstPage: false) }
        switch state {
        case .idle:
            return .placeholder
        case .loading:
            return isLoadingGenres ? .placeholder : .grid(awaitingFirstPage: true)
        case .failed(let message):
            return .failed(title: "Couldn’t Load \(title)", message: message)
        case .loaded:
            if isRefreshing { return .grid(awaitingFirstPage: false) }
            let message = selectedGenre == nil
                ? "There’s nothing in \(title) yet."
                : "Nothing in \(title) matches the current genre."
            return .empty(title: "No Items", message: message)
        }
    }

    /// Whether the sort and genre controls show in the content, where Apple TV keeps them. A grid
    /// a genre emptied keeps them, or nothing on screen could clear the genre.
    public var showsControls: Bool {
        switch phase {
        case .grid: true
        case .empty: selectedGenre != nil
        case .placeholder, .failed: false
        }
    }

    /// The library's name, or the server's for a Favorites section.
    public let title: String

    /// Showing the blocking full-screen failure with no items — the state an offline→online
    /// recovery should re-`load()`. The refresh-error *banner* (`refreshErrorMessage`, stale
    /// items still visible) is deliberately excluded: it keeps its manual "Try Again".
    public var isStalled: Bool { if case .failed = state, items.isEmpty { true } else { false } }

    /// The grid's order and filter. Read-only from outside; changing either goes through
    /// `setSort`/`setFilter`, which is what also refetches.
    ///
    /// Deliberately NOT `didSet`-driven. Under `@Observable` these are rewritten into computed
    /// properties over generated `_sort`/`_filter` storage, so `self.sort = sort` in `init` runs the
    /// *setter* — property observers are only skipped for a genuine stored-property initialization.
    /// A `didSet` here therefore fired during `init` and armed a reload nobody asked for, which then
    /// raced the caller's own `load()` and could make it bail on `guard state != .loading` (dropping
    /// `loadGenres()` with it, so the genre picker came up permanently empty). Explicit setters make
    /// the fetch trigger a call, not a side effect of assignment.
    private(set) var sort: ItemSort
    private(set) var filter: ItemFilter

    /// Adopt a new order and refetch from the server. A no-op when unchanged, so repeated fan-out
    /// from a coordinator costs nothing.
    func setSort(_ newSort: ItemSort) {
        guard newSort != sort else { return }
        sort = newSort
        Task { await reload() }
    }

    /// Adopt a new filter and refetch from the server. A no-op when unchanged.
    func setFilter(_ newFilter: ItemFilter) {
        guard newFilter != filter else { return }
        filter = newFilter
        Task { await reload() }
    }

    // Picker lenses over the value-type `sort`/`filter`, so the views drive these
    // (`vm.selectedGenre`, `vm.sortField`, `vm.sortDirection`) instead of hand-rolling
    // `Binding(get:set:)` per call site. Each setter writes back through `setSort`/`setFilter`, so
    // the refetch happens; each getter reads the stored value, so `@Observable` tracks it.
    public var genreMenu: GenreMenu { GenreMenu(genres: availableGenres, selected: selectedGenre, isLoading: isLoadingGenres) }

    public var sortMenu: LibrarySortMenu { LibrarySortMenu(library: sort) }

    public var selectedGenre: String? {
        // One genre at a time — a title can carry several, so this is "show me everything tagged X",
        // not a mutually-exclusive bucket. nil clears the filter.
        get { filter.genres.first }
        set {
            var updated = filter
            updated.genres = newValue.map { [$0] } ?? []
            setFilter(updated)
        }
    }
    public var sortField: ItemSort.Field {
        get { sort.field }
        // Picking a field adopts its natural direction (dates newest-first,
        // titles A→Z) instead of inheriting the previous field's order — the
        // direction palette re-labels per field, so a carried-over direction
        // would silently flip meaning ("Newest" → "Z to A").
        set { setSort(ItemSort(field: newValue, direction: newValue.naturalDirection)) }
    }
    public var sortDirection: ItemSort.Direction {
        get { sort.direction }
        set { setSort(ItemSort(field: sort.field, direction: newValue)) }
    }

    private var cursor: PageCursor?
    private var inFlight: Task<Void, Never>?
    private var genreTask: Task<Void, Never>?
    /// The last genre request failed, so what `availableGenres` says is out of date.
    private var genresFailed = false
    /// Monotonic token so only the latest reset fetch may mutate refresh UI state.
    private var fetchGeneration: UInt = 0
    private let repo: LibraryRepository
    /// Which source this grid is browsing. A grid is always single-server, so it ignores user-data
    /// broadcasts from any other source — matching on `itemID` alone would let a favorite toggled on
    /// one server repaint (or, in a Favorites scope, REMOVE) a same-id row from another. Jellyfin
    /// derives item GUIDs deterministically from the media path, so that id collision is real.
    private let source: MediaSourceID
    private let scope: LibraryScope
    private var changesTask: Task<Void, Never>?

    /// - Parameters:
    ///   - sort: the grid's starting order, and `filter` its starting filter. Seeding them here
    ///     arms no fetch at all — the grid stays `.idle` until the caller's own `load()` — so a
    ///     coordinator that opens several grids on an already-chosen sort (the Favorites wall)
    ///     gets exactly one fetch per grid, on that sort.
    init(
        repo: LibraryRepository,
        title: String,
        source: MediaSourceID,
        scope: LibraryScope,
        userDataActions: UserDataActions,
        sort: ItemSort = .defaultForLibrary,
        filter: ItemFilter = ItemFilter()
    ) {
        self.repo = repo
        self.title = title
        self.source = source
        self.scope = scope
        self.sort = sort
        self.filter = filter
        // Own the iterating Task; cancelled below alongside the grid's other in-flight work.
        changesTask = userDataActions.subscribe { [weak self] change in
            self?.apply(change)
        }
    }

    isolated deinit {
        inFlight?.cancel()
        genreTask?.cancel()
        changesTask?.cancel()
    }

    /// React to a user-data change from any surface. A Favorites-scope grid drops an item
    /// outright once `change.unfavorited` reports it's no longer a favorite (plain removal, no
    /// extra animation — it just no longer belongs), and refetches when one became a favorite, since
    /// only the server knows where it sorts. Either way it asks for the genres again.
    /// `unfavorited` itself is gated on
    /// `operation == .favorite`: a played-operation `UserItemData` can omit the favorite field
    /// entirely, which `UserItemDataDto.toUserItemData()` maps absent→false, so without that
    /// gate marking a favorited item watched would read as "unfavorited" and wrongly vanish it
    /// from Favorites. Every other change (including a played change here) patches the matching
    /// item's `userData` in place via `change.merged(into:)` — not the raw payload, for the
    /// same absent-field reason: adopting it wholesale would flip the field the OTHER operation
    /// owns to its DTO default. That in-place patch updates the watched badge / favorite-derived
    /// UI automatically since `MediaThumbnail` reads the item. Either way `state` stays `.loaded`
    /// — no re-skeleton. Early-outs when the grid doesn't hold `itemID` at all, skipping the
    /// array rebuild.
    private func apply(_ change: UserDataActions.Change) {
        guard change.source == source else { return }
        if case .favorites = scope, change.operation == .favorite {
            if change.unfavorited {
                if let index = items.firstIndex(where: { $0.id == change.itemID }) {
                    items.remove(at: index)
                    // The server counts pages over what is left, so the next one starts a title sooner.
                    cursor = cursor.map { .startIndex($0.startIndex - 1) }
                }
            } else {
                Task { await reload(keepingLength: true) }
            }
            loadGenres()
            return
        }
        guard let index = items.firstIndex(where: { $0.id == change.itemID }) else { return }
        items[index] = items[index].withUserData(change.merged(into: items[index].userData))
    }

    public func load() async {
        // Awaiting `load()` means "settle this grid", so a fetch already in flight is joined, never
        // silently dropped: a sort change (which drives `reload()`) can beat the view's first
        // `load()` to the punch, and returning early there left the caller believing the grid had
        // settled AND skipped the genre fetch — `reload()` doesn't do genres. `genreTask == nil` is
        // exactly "genres were never requested", so the join repairs that without restarting a
        // genre fetch that's already running or done.
        if state == .loading {
            if genreTask == nil {
                isLoadingGenres = true
                loadGenres()
            }
            await inFlight?.value
            return
        }
        refresh = .idle
        state = .loading
        let generation = beginResetFetch()
        isLoadingGenres = true
        loadGenres()
        await fetchPage(reset: true, generation: generation)
    }

    public func retryRefresh() async {
        guard refreshErrorMessage != nil else { return }
        await reload()
    }

    private func loadGenres() {
        genreTask?.cancel()
        genresFailed = false
        genreTask = Task {
            let genres: [String]?
            do {
                genres = try await repo.genres(in: scope)
            } catch {
                Log.ui.error("LibraryGrid genres failed: \(error.networkDiagnostic)")
                genres = nil
            }
            guard !Task.isCancelled else { return }
            if let genres { availableGenres = genres } else { genresFailed = true }
            isLoadingGenres = false
        }
    }

    var needsRecovery: Bool { isStalled || genresFailed }

    /// What an offline→online recovery runs: the grid again when it never loaded, or only the
    /// genres when those alone failed.
    func recover() async {
        if isStalled { await load() } else if genresFailed { loadGenres() }
    }

    /// A tile came on screen. The last one fetches the next page, so the grid pages as it scrolls.
    public func tileAppeared(_ item: Item) async {
        guard item.id == items.last?.id else { return }
        await loadMore()
    }

    /// Not after a failed refetch: the next page would come in the order just picked, under titles
    /// still in the old one. Try Again comes first.
    private func loadMore() async {
        guard !isLoadingMore, case .idle = refresh, cursor != nil, state == .loaded else { return }
        isLoadingMore = true
        await fetchPage(reset: false)
        isLoadingMore = false
    }

    /// - Parameter keepingLength: fetches as many titles as are on screen instead of the first page,
    ///   so a grid scrolled past it stays where it was.
    private func reload(keepingLength: Bool = false) async {
        // Drive fetchPage directly rather than going through load(): a
        // sort/filter change can land while the first load is still in
        // flight (state == .loading). load()'s `guard state != .loading`
        // would then bail, leaving the grid stuck on the spinner forever.
        // We've already cancelled the in-flight task, so a fresh fetch is safe.
        inFlight?.cancel()
        let generation = beginResetFetch()

        // Titles on screen stay as they are, cursor included, until the refetch lands: a watched
        // or favorite change made meanwhile is kept if it fails.
        if items.isEmpty {
            refresh = .idle
            state = .loading
        } else {
            refresh = .reloading
        }
        if genresFailed { loadGenres() }
        await fetchPage(reset: true, generation: generation, atLeast: keepingLength ? items.count + 1 : 0)
    }

    private func beginResetFetch() -> UInt {
        fetchGeneration &+= 1
        return fetchGeneration
    }

    private func isCurrentResetFetch(_ generation: UInt) -> Bool {
        generation == fetchGeneration
    }

    private func fetchPage(reset: Bool, generation: UInt? = nil, atLeast count: Int = 0) async {
        let snapshotSort = sort
        let snapshotFilter = filter
        let snapshotCursor = reset ? nil : cursor
        inFlight = Task {
            do {
                let page = try await repo.items(
                    in: scope,
                    filter: snapshotFilter,
                    sort: snapshotSort,
                    cursor: snapshotCursor,
                    atLeast: count
                )
                guard !Task.isCancelled else { return }
                if let generation, !isCurrentResetFetch(generation) { return }

                if reset {
                    items = page.items
                } else {
                    items.append(contentsOf: page.items)
                }
                cursor = page.nextCursor
                state = .loaded
                // `Refresh` is not Equatable, so an unchanged write would notify per page.
                if case .idle = refresh {} else { refresh = .idle }
            } catch let error as AppError {
                if !Task.isCancelled {
                    handleFetchFailure(error.userMessage, reset: reset, generation: generation)
                }
            } catch {
                if !Task.isCancelled {
                    Log.ui.error("LibraryGrid load unexpected: \(String(describing: type(of: error)))")
                    handleFetchFailure("Something went wrong.", reset: reset, generation: generation)
                }
            }
        }
        await inFlight?.value
    }

    private func handleFetchFailure(_ message: String, reset: Bool, generation: UInt?) {
        if let generation, !isCurrentResetFetch(generation) { return }

        Log.ui.error("LibraryGrid load failed: \(message)")

        if reset {
            if items.isEmpty {
                refresh = .idle
                state = .failed(message)
            } else {
                refresh = .failed(message)
            }
        } else if items.isEmpty {
            state = .failed(message)
        }
    }
}