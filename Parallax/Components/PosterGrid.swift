import SwiftUI
import ParallaxCore
import ParallaxJellyfin
import ParallaxFeatures

/// What a refresh of posters already on screen failed with, and its retry. The tiles stay up, so it
/// is a line above them.
struct GridRefreshNotice: View {
    let grid: LibraryGridViewModel

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        if let message = grid.refreshErrorMessage {
            RetryNotice(message: message) { Task { await grid.retryRefresh() } }
                .padding(.top, Space.s8)
                // A focused poster grows into whatever is above it.
                .padding(.bottom, idiom == .tv ? AppLayout.chipRowBottomClearance : Space.s8)
        }
    }
}

/// A server's posters, as far as they have loaded: a library, or that server's favorites.
///
/// The tiles, the dimming and the next page's row each read the model in a view of their own, so a
/// refresh or a new page doesn't redraw the tiles.
struct PosterGrid: View {
    let grid: LibraryGridViewModel
    let session: Session

    var body: some View {
        VStack(spacing: 0) {
            Posters(grid: grid, session: session)
                .staleWhileRevalidate(isRefreshing: grid.isRefreshing)
            NextPage(grid: grid)
        }
    }

    private struct Posters: View {
        let grid: LibraryGridViewModel
        let session: Session

        @Environment(\.appIdiom) private var idiom

        var body: some View {
            TileGrid(
                items: grid.items,
                columns: AppLayout.posterGridColumns(idiom: idiom),
                onTileAppear: { _, item in Task { await grid.tileAppeared(item) } }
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

    private struct NextPage: View {
        let grid: LibraryGridViewModel

        @Environment(\.appIdiom) private var idiom

        var body: some View {
            if grid.isLoadingMore {
                TileGridPlaceholder(rows: 1, columns: AppLayout.posterGridColumns(idiom: idiom))
                    .skeletonShimmer()
                    .padding(.vertical, Space.s12)
            }
        }
    }
}
