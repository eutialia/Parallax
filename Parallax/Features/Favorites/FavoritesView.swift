import SwiftUI
import ParallaxCore
import ParallaxJellyfin
import ParallaxFeatures

/// What `crossfadeStateSwap` tells apart.
private enum FavoritesContentPhase: Hashable {
    case wall
    case failed
    case empty
}

/// The favorites of every signed-in Jellyfin server, one titled section each, which pages itself.
///
/// One server still gets a title: it says why the sort starts over partway down, and without it the
/// screen would change shape when a second server is added.
struct FavoritesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.appIdiom) private var idiom

    @State private var favorites = FavoritesViewModel()

    var body: some View {
        content
            .crossfadeStateSwap(contentPhase)
            .tileWallBar(RootTabs.favoritesTitle, filter: favorites.selectedGenre) {
                FavoritesSortControls(favorites: favorites)
            }
            .itemDetailNavigation()
            .screenFloor()
            .task { await favorites.run(in: app) }
    }

    private var contentPhase: FavoritesContentPhase {
        switch favorites.screen {
        case .placeholder, .wall: .wall
        case .failed: .failed
        case .empty: .empty
        }
    }

    private var isLoading: Bool {
        if case .placeholder = favorites.screen { true } else { false }
    }

    @ViewBuilder
    private var content: some View {
        switch favorites.screen {
        case .failed(let title, let message):
            StatusStateView.failure(title, message: message)
        case .empty(let title, let message):
            VStack(spacing: 0) {
                if idiom == .tv, favorites.showsControls { FavoritesSortControls(favorites: favorites) }
                StatusStateView(title: title, systemImage: "heart", message: message)
                    .environment(\.statusStateProvidesTVFocusTarget, !favorites.showsControls)
            }
        case .placeholder, .wall:
            wall
        }
    }

    private var wall: some View {
        TileWall(isLoading: isLoading) {
            VStack(spacing: 0) {
                if idiom == .tv { FavoritesSortControls(favorites: favorites) }
                VStack(spacing: AppLayout.sectionGap(idiom: idiom)) {
                    ForEach(favorites.visibleSections) { FavoritesSection(section: $0) }
                }
            }
        } placeholder: {
            VStack(spacing: 0) {
                if idiom == .tv { SortControls(placeholder: LibrarySortMenu.placeholder, genres: .placeholder) }
                // Redacted, the name is a bar as tall as the real one.
                TileSection(heading: SectionHeading(title: "Media Server")) {
                    TileGridPlaceholder(rows: StubCount.gridRows, columns: AppLayout.posterGridColumns(idiom: idiom))
                }
                .redacted(reason: .placeholder)
            }
        }
    }
}

private struct FavoritesSection: View {
    let section: FavoritesViewModel.Section

    var body: some View {
        TileSection(heading: section.heading) {
            // A server that can't be reached is named, or its favorites would just seem to be gone.
            if let message = section.failureMessage {
                RetryNotice(message: message) { Task { await section.grid.load() } }
            } else {
                VStack(spacing: 0) {
                    GridRefreshNotice(grid: section.grid)
                    PosterGrid(grid: section.grid, session: section.session)
                }
            }
        }
    }
}

/// Read in a view of its own so a change doesn't redraw the wall.
private struct FavoritesSortControls: View {
    let favorites: FavoritesViewModel

    var body: some View {
        SortControls(
            menu: favorites.sortMenu,
            genres: favorites.genreMenu,
            onSelectField: { favorites.sortField = $0 },
            onSelectDirection: { favorites.sortDirection = $0 },
            onSelectGenre: { favorites.selectedGenre = $0 }
        )
    }
}
