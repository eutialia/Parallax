import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// `LibraryGridView.body`'s branch discriminator — see `crossfadeStateSwap`. The skeleton and the
/// grid are one `.wall`: they share a scroll view, and swap inside it.
private enum LibraryContentPhase: Hashable {
    case wall
    case failed
    case empty
}

/// One server collection's poster grid. Always SINGLE-server: the sidebar tab and the Library-list
/// drill-down both open exactly one library. The cross-server Favorites wall is `FavoritesView`,
/// which stacks one `LibraryGridViewModel` per server under its own header rather than merging them.
struct LibraryGridView: View {
    let collection: MediaCollection
    /// The Jellyfin session backing this grid. The grid is Jellyfin-only — file-server shares route to
    /// `FileBrowseView` from the sidebar/list, never here — so the session drives both the repo
    /// (`jellyfinLibraryRepoFactory(session)`) and per-tile detail pushes (via `ItemNavigator`).
    let session: Session

    private var title: String { collection.name }

    @Environment(AppModel.self) private var app
    @Environment(\.appIdiom) private var idiom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Jellyfin items carry 2:3 portrait posters; this drives BOTH the tile aspect ratio and the
    /// column count so the grid, its first-load placeholder, and the load-more strip stay in
    /// lockstep. (the file-server 16:9 landscape wall lives in `FileBrowseView`, not here.)
    private var columns: Int { AppLayout.posterGridColumns(idiom: idiom) }
    @State private var viewModel: LibraryGridViewModel?

    var body: some View {
        Group {
            switch viewModel?.phase {
            case .failed(let title, let message):
                StatusStateView.failure(title, message: message)
            case .empty(let title, let message):
                VStack(spacing: 0) {
                    if idiom == .tv, let vm = viewModel, vm.showsControls {
                        headerControls(vm: vm)
                    }
                    StatusStateView(title: title, systemImage: "rectangle.stack", message: message)
                }
            case nil, .placeholder, .grid:
                wall
            }
        }
        // iOS-only crossfade of the wall→failed/empty swap; see
        // `crossfadeStateSwap`. Applied here, INSIDE the chrome modifiers below (navigationTitle,
        // toolbar, `.task`, …) so those stay on a stable outer node — a phase flip must not
        // re-fire `loadViewModel()`'s `.task` or tear down navigation/toolbar state. tvOS hard-cuts
        // as before.
        .crossfadeStateSwap(contentPhase)
        // The grid owns its own title (the library name) so both iOS entry points — iPhone's
        // Library-list drill-down and iPad's direct sidebar tab — show it.
        // tvOS deliberately omits it: the collapsed sidebar's top-left already carries the library
        // name (from the selected tab's label), so an in-content title would just duplicate it.
        #if !os(tvOS)
        .mediaWallTitle(title, filter: viewModel?.genreMenu.selected, idiom: idiom)
        // iPhone + iPad carry ONE combined Sort menu in the nav bar's trailing edge — direction
        // tiles on top, sort fields below, genre folded in as a submenu. Unconditional (not
        // gated on the view model): a toolbar item inserted mid-push doesn't render until the
        // transition settles, so the button was blinking in late. tvOS instead keeps Genre +
        // Sort as in-content chips (see `gridContent`): toolbar items don't join its focus
        // engine, and the header must stay focus-reachable.
        .toolbar { libraryControlsToolbar }
        #endif
        .itemDetailNavigation()
        .screenFloor()
        .task { await loadViewModel() }
    }

    private var contentPhase: LibraryContentPhase {
        switch viewModel?.phase {
        case nil, .placeholder, .grid: .wall
        case .failed: .failed
        case .empty: .empty
        }
    }

    /// A background page fetch doesn't move this, so the swap can't compound with the grid's own
    /// `staleWhileRevalidate` dim on a sort or filter refetch.
    private var showsSkeleton: Bool {
        if case .grid = viewModel?.phase { false } else { true }
    }

    /// One-shot view-model construction for the `.task`: build the repo-backed model and
    /// kick the first page. Idempotent — a `.task` re-fire (server switch) with the model
    /// already present is a no-op.
    private func loadViewModel() async {
        guard viewModel == nil else { return }
        let vm = await app.libraryGrid(for: collection, on: session)
        viewModel = vm
        await vm.load()
    }

    /// One scroll view for the skeleton and the grid. The bar's large title follows the scroll
    /// view under it, and blinked when the arrival replaced that scroll view.
    private var wall: some View {
        ScrollView {
            Group {
                if let vm = viewModel, case .grid(let awaitingFirstPage) = vm.phase {
                    VStack(spacing: 0) {
                        // tvOS: Genre + Sort scroll WITH the grid (in-content), side by side (Genre ⇄
                        // Sort is left/right, header ⇄ grid is up/down). They live inside the focusable
                        // scroll so the focus engine can climb back up to them after scrolling down — a
                        // pinned header sits outside that scroll and can't be refocused via the remote.
                        // iPhone/iPad carry the controls in the nav bar instead (see `body`'s toolbar).
                        if idiom == .tv, vm.showsControls {
                            headerControls(vm: vm)
                            if let message = vm.refreshErrorMessage {
                                refreshErrorBanner(message: message, vm: vm)
                            }
                        }
                        gridScrollContent(vm: vm, awaitingFirstPage: awaitingFirstPage)
                    }
                } else {
                    LibraryGridLoadingPlaceholder(columns: columns)
                }
            }
            .crossfadeStateSwap(showsSkeleton)
        }
        .scrollDisabled(showsSkeleton)
        // tvOS hosts this grid only as a sidebar tab ROOT, so it always takes the root-chrome
        // bypass — the wall rests at title-safe like every other wall instead of 60pt lower
        // under the collapsed-pill band. See `mediaWallContentMargins`.
        .mediaWallContentMargins(tvRootChromeBypass: true)
        // iPhone/iPad: pin the refresh-error banner as a top BAR — `safeAreaBar` gives it the
        // system's bar treatment in the scroll-edge region (the old `safeAreaInset` +
        // opaque `Color.background` was exactly the "extra background behind the bar" the
        // new design warns against). tvOS folds the banner into the scroll content above.
        .safeAreaBar(edge: .top, spacing: 0) {
            if idiom != .tv, let vm = viewModel, let message = vm.refreshErrorMessage {
                refreshErrorBanner(message: message, vm: vm)
            }
        }
    }

    private func refreshErrorBanner(message: String, vm: LibraryGridViewModel) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.notice)
                .foregroundStyle(Color.secondaryLabel)
                .lineLimit(LineLimit.notice)
            Spacer(minLength: Space.s8)
            Button("Try Again") { Task { await vm.retryRefresh() } }
                .font(.noticeAction)
        }
        .padding(.horizontal, AppLayout.contentHMargin(idiom: idiom))
        .padding(.vertical, Space.s8)
        // No opaque backing on iPhone/iPad: the banner rides `safeAreaBar`, whose scroll-edge
        // treatment IS the backing — a fill here would re-create the "extra background behind
        // the bar" the migration removed. tvOS still inlines the banner in scroll content
        // (no bar hosting), so it keeps its own fill.
        #if os(tvOS)
        .background(Color.fill)
        #endif
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func gridScrollContent(vm: LibraryGridViewModel, awaitingFirstPage: Bool) -> some View {
        if awaitingFirstPage {
            AdaptivePosterGridLoadingSkeleton(tileCount: columns * StubCount.gridRows, fixedColumns: columns)
        } else {
            LibraryItemsGrid(vm: vm, session: session, columns: columns)
                // Isolated modifier so toggling `vm.isRefreshing` doesn't invalidate `LibraryGridView`
                // or rebuild every `ItemNavigator` closure in the grid.
                .modifier(LibraryRefreshDimModifier(vm: vm, reduceMotion: reduceMotion))
            // Isolated footer so pagination (`vm.isLoadingMore`) doesn't re-evaluate `LibraryGridView`
            // and all mounted poster tiles on every page boundary.
            LibraryLoadMoreFooter(vm: vm, columns: columns)
        }
    }

    /// Centered Genre + Sort control row — tvOS only, living INSIDE the scroll content (see
    /// `gridContent`) so the focus engine can scroll back up to it. Shared with the Favorites wall,
    /// which drives the identical controls from its own coordinator.
    private func headerControls(vm: LibraryGridViewModel) -> some View {
        LibraryHeaderControls(
            sortMenu: vm.sortMenu,
            genreMenu: vm.genreMenu,
            onSelectField: { vm.sortField = $0 },
            onSelectDirection: { vm.sortDirection = $0 },
            onSelectGenre: { vm.selectedGenre = $0 }
        )
    }

    #if !os(tvOS)
    /// Nav-bar placement of the library controls (iPhone + iPad): ONE menu carrying the
    /// Photos-style direction tiles, the sort fields, and Genre as a nested submenu
    /// (see `LibrarySortMenuButton`).
    /// Renders from plain values so it can mount before the view model exists.
    @ToolbarContentBuilder
    private var libraryControlsToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            LibrarySortMenuButton(
                sortMenu: viewModel?.sortMenu ?? .placeholder,
                genreMenu: viewModel?.genreMenu ?? GenreMenu(genres: [], selected: nil),
                onSelectField: { viewModel?.sortField = $0 },
                onSelectDirection: { viewModel?.sortDirection = $0 },
                onSelectGenre: { viewModel?.selectedGenre = $0 }
            )
        }
    }
    #endif

}

/// Isolated grid body so `LibraryGridView` toolbar/loading-footer updates don't re-evaluate the grid.
private struct LibraryItemsGrid: View {
    let vm: LibraryGridViewModel
    let session: Session
    let columns: Int

    var body: some View {
        MediaGrid(
            items: vm.items,
            fixedColumns: columns,
            onTileAppear: { item in Task { await vm.tileAppeared(item) } }
        ) { item in
            ItemNavigator(item: item, session: session) {
                MediaTile(
                    text: item.gridText,
                    imageRef: item.gridImageRef,
                    session: session,
                    watched: .init(item),
                    aspectRatio: MediaImage.poster
                )
            }
        }
    }
}

private struct LibraryRefreshDimModifier: ViewModifier {
    let vm: LibraryGridViewModel
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content.staleWhileRevalidate(isRefreshing: vm.isRefreshing, reduceMotion: reduceMotion)
    }
}

private struct LibraryLoadMoreFooter: View {
    let vm: LibraryGridViewModel
    let columns: Int

    var body: some View {
        if vm.isLoadingMore {
            AdaptivePosterGridLoadingSkeleton(tileCount: columns, fixedColumns: columns)
                .padding(.vertical, Space.s12)
        }
    }
}

/// First-load placeholder, drawn inside the wall's scroll view: genre-pill row above a
/// poster-grid skeleton, laid out to match the loaded grid so content doesn't shift in when it
/// arrives.
private struct LibraryGridLoadingPlaceholder: View {
    /// Column count comes from `LibraryGridView` so the placeholder lays out the exact poster grid
    /// the loaded content will — no shift when the real grid swaps in.
    let columns: Int

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        VStack(spacing: 0) {
            // The loaded tvOS header itself, redacted — its chips render as flat capsules over
            // the hidden real Menus, so the row's geometry is the shipping control's and the
            // swap is shift-free. iPhone/iPad carry those controls in the nav bar, not the
            // content, so they skip the row entirely.
            if idiom == .tv {
                LibraryHeaderControlsSkeleton()
            }
            AdaptivePosterGridLoadingSkeleton(tileCount: columns * StubCount.gridRows, fixedColumns: columns, shimmer: false)
        }
        // ONE shimmer clock for the whole placeholder, so the tvOS chip row sweeps with the
        // tiles instead of standing still beside them (hence the un-shimmered grid).
        .skeletonShimmer()
    }
}
