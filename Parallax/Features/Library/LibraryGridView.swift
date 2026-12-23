import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// What `crossfadeStateSwap` tells apart. The placeholder and the grid are one `.wall`, and swap
/// inside it.
private enum LibraryContentPhase: Hashable {
    case wall
    case failed
    case empty
}

/// One library's posters, from one server. Favorites, which spans the servers, is `FavoritesView`.
struct LibraryGridView: View {
    let collection: MediaCollection
    let session: Session

    @Environment(AppModel.self) private var app
    @Environment(\.appIdiom) private var idiom
    @State private var grid: LibraryGridViewModel?

    var body: some View {
        Group {
            switch grid?.phase {
            case .failed(let title, let message):
                StatusStateView.failure(title, message: message)
            case .empty(let title, let message):
                VStack(spacing: 0) {
                    if idiom == .tv, let grid, grid.showsControls { LibrarySortControls(grid: grid) }
                    StatusStateView(title: title, systemImage: "rectangle.stack", message: message)
                        .environment(\.statusStateProvidesTVFocusTarget, grid?.showsControls != true)
                }
            case nil, .placeholder, .grid:
                wall
            }
        }
        // Inside the bar and the task, which have to outlive a change of phase.
        .crossfadeStateSwap(contentPhase)
        .tileWallBar(collection.name, filter: grid?.genreMenu.selected) { LibrarySortControls(grid: grid) }
        .itemDetailNavigation()
        .screenFloor()
        .task {
            guard grid == nil else { return }
            let opened = await app.libraryGrid(for: collection, on: session)
            grid = opened
            await opened.load()
        }
    }

    private var contentPhase: LibraryContentPhase {
        switch grid?.phase {
        case nil, .placeholder, .grid: .wall
        case .failed: .failed
        case .empty: .empty
        }
    }

    private var isLoading: Bool {
        if case .grid = grid?.phase { false } else { true }
    }

    private var wall: some View {
        TileWall(isLoading: isLoading) {
            if let grid, case .grid(let awaitingFirstPage) = grid.phase {
                VStack(spacing: 0) {
                    if idiom == .tv {
                        LibrarySortControls(grid: grid)
                        refreshError(in: grid)
                    }
                    if awaitingFirstPage {
                        placeholder.skeletonShimmer()
                    } else {
                        PosterGrid(grid: grid, session: session)
                    }
                }
            }
        } placeholder: {
            VStack(spacing: 0) {
                if idiom == .tv { SortControls(placeholder: LibrarySortMenu.placeholder, genres: .placeholder) }
                placeholder
            }
        }
        // The soft edge has faded out by the line under the bar, which would sit on bare posters.
        .scrollEdgeEffectStyle(grid?.refreshErrorMessage == nil ? nil : .hard, for: .top)
        .safeAreaBar(edge: .top, spacing: 0) {
            if idiom != .tv, let grid {
                refreshError(in: grid)
                    .padding(.horizontal, AppLayout.contentHMargin(idiom: idiom))
            }
        }
    }

    private var placeholder: some View {
        TileGridPlaceholder(rows: StubCount.gridRows, columns: AppLayout.posterGridColumns(idiom: idiom))
    }

    /// The tiles stay up, so what failed is a line above them.
    @ViewBuilder
    private func refreshError(in grid: LibraryGridViewModel) -> some View {
        if let message = grid.refreshErrorMessage {
            RetryNotice(message: message) { Task { await grid.retryRefresh() } }
                .padding(.top, Space.s8)
                // A focused poster grows into whatever is above it.
                .padding(.bottom, idiom == .tv ? AppLayout.chipRowBottomClearance : Space.s8)
        }
    }
}

/// The grid's sort and genre, read in a view of its own so a change doesn't redraw the wall. There
/// before the grid is: a toolbar item added during a push shows up only once the push has settled.
private struct LibrarySortControls: View {
    let grid: LibraryGridViewModel?

    var body: some View {
        SortControls(
            menu: grid?.sortMenu ?? .placeholder,
            genres: grid?.genreMenu ?? .placeholder,
            onSelectField: { grid?.sortField = $0 },
            onSelectDirection: { grid?.sortDirection = $0 },
            onSelectGenre: { grid?.selectedGenre = $0 }
        )
    }
}
