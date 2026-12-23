import SwiftUI
import ParallaxCore
import ParallaxFeatures

/// A screen of tiles: a library, the favorites, a folder on a share.
///
/// One scroll view holds the placeholder and then the tiles. The bar's large title follows the
/// scroll view under it, and blinks when that scroll view is replaced.
struct TileWall<Tiles: View, Placeholder: View>: View {
    let isLoading: Bool
    /// A tab's first screen, which on Apple TV has the tab's pill over it.
    var isTabRoot = true
    @ViewBuilder let tiles: () -> Tiles
    @ViewBuilder let placeholder: () -> Placeholder

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        ScrollView {
            Group {
                if isLoading {
                    placeholder()
                        .skeletonShimmer()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Loading")
                        // With nothing to focus, Menu would leave the app and not the page.
                        .tvFocusableSurface()
                } else {
                    tiles()
                }
            }
            .crossfadeStateSwap(isLoading)
        }
        .scrollDisabled(isLoading)
        .contentMargins(.horizontal, AppLayout.contentHMargin(idiom: idiom), for: .scrollContent)
        .contentMargins(.top, topMargin, for: .scrollContent)
        .contentMargins(.bottom, focusLift, for: .scrollContent)
        .ignoresSafeArea(.container, edges: passesUnderPill ? .top : [])
    }

    /// Room for a tile at the edge to grow in focus, inside the scroll view's clip.
    private var focusLift: CGFloat { idiom == .tv ? Space.s40 : 0 }

    /// Under the pill Apple TV reserves another 60pt, which a pushed page doesn't have. No API drops
    /// that part alone, so the wall drops the whole inset and puts the title-safe part back.
    private var topMargin: CGFloat { focusLift + (passesUnderPill ? AppLayout.tvTitleSafeVInset : 0) }

    private var passesUnderPill: Bool { idiom == .tv && isTabRoot }
}

extension View {
    /// The bar over a wall: its name, the genre that narrows it, and how it is sorted. Apple TV has
    /// no bar: the tab's pill names the wall, and the sort row is above the tiles.
    func tileWallBar(_ title: String, filter: String? = nil, @ViewBuilder sort: () -> some View) -> some View {
        #if os(tvOS)
        self
        #else
        modifier(TileWallBar(title: title, filter: filter, sort: sort()))
        #endif
    }
}

#if !os(tvOS)
private struct TileWallBar<Sort: View>: ViewModifier {
    let title: String
    let filter: String?
    let sort: Sort

    @Environment(\.appIdiom) private var idiom

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationSubtitle(filter ?? "")
            // iPad's tab bar sits where an inline title would, and replaces it.
            .toolbarTitleDisplayMode(idiom == .regular ? .large : .inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { sort }
            }
    }
}
#endif

#if DEBUG
/// A wall loading and loaded, side by side: the tiles have to land where their placeholders are.
private struct TileWallCatalog: View {
    let columns: Int
    var isTitled = false

    var body: some View {
        HStack(spacing: 0) {
            wall(isLoading: true)
            wall(isLoading: false)
        }
        .screenFloor()
    }

    private func wall(isLoading: Bool) -> some View {
        TileWall(isLoading: isLoading) {
            section {
                TileGrid(items: (0..<columns * 2).map(SkeletonItem.init), columns: columns) { _ in
                    Button {} label: {
                        if isTitled {
                            MediaTile(
                                text: .underArt("Big Buck Bunny.mkv", leading: "1.4 GB", trailing: "9 min"),
                                artwork: .none,
                                aspectRatio: MediaImage.landscape
                            )
                            .lockup()
                        } else {
                            MediaTile(text: .poster("Heat"), artwork: .none, aspectRatio: MediaImage.poster)
                        }
                    }
                    .pressableTileButton()
                }
            }
        } placeholder: {
            section {
                TileGridPlaceholder(
                    rows: 2,
                    columns: columns,
                    aspectRatio: isTitled ? MediaImage.landscape : MediaImage.poster,
                    metadataLines: isTitled ? StubCount.tileLines : 0
                )
            }
            .redacted(reason: .placeholder)
        }
    }

    @ViewBuilder
    private func section(@ViewBuilder _ grid: () -> some View) -> some View {
        if isTitled {
            TileSection(heading: SectionHeading(title: "Videos"), content: grid)
        } else {
            grid()
        }
    }
}

#Preview("Wall · posters") {
    TileWallCatalog(columns: 3)
}

#Preview("Wall · titled, words under each tile") {
    TileWallCatalog(columns: 2, isTitled: true)
}
#endif
