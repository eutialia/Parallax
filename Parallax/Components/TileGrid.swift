import SwiftUI

/// Tiles in even columns, with room between them for the lift a tile takes in focus on Apple TV.
/// The scroll view around it owns the side margins.
struct TileGrid<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    let columns: Int
    var onTileAppear: ((Int, Item) -> Void)?
    @ViewBuilder let tile: (Item) -> Tile

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: AppLayout.posterGridColumnSpacing(idiom: idiom), alignment: .top),
                count: columns
            ),
            spacing: AppLayout.posterGridRowSpacing(idiom: idiom)
        ) {
            ForEach(items.enumerated(), id: \.element.id) { index, item in
                tile(item).onAppear { onTileAppear?(index, item) }
            }
        }
        // Coming from the chips, or from a section with other columns, the remote's Down aims
        // straight below. A row too short to reach there would leave the focus where it was.
        .tvFocusSection()
    }
}

/// The grid before its tiles arrive.
struct TileGridPlaceholder: View {
    let rows: Int
    let columns: Int
    var aspectRatio = MediaImage.poster
    /// The lines under each tile.
    var metadataLines = 0

    var body: some View {
        TileGrid(items: (0..<rows * columns).map(SkeletonItem.init), columns: columns) { _ in
            MediaTileSkeleton(aspectRatio: aspectRatio, metadataLines: metadataLines)
        }
    }
}
