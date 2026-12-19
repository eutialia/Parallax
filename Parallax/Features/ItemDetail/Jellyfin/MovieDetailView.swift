import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

struct MovieDetailView: View {
    let itemID: ItemID
    let session: Session

    @Environment(AppModel.self) private var app
    @Environment(\.appIdiom) private var idiom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewModel: MovieDetailViewModel?
    // The hero band's stretch + parallax channel — same wiring as Home (see `heroScrollChannel`).
    @State private var heroScroll = HeroScrollState()
    @State private var barTitle = BarTitleReveal()

    /// `crossfadeStateSwap`'s discriminator for `body`'s Group. Only `vm.state`'s own case, not
    /// `vm.isRefreshing` — a post-playback refresh keeps `.loaded` throughout, so it can't
    /// compound with the page's own `staleWhileRevalidate` dim.
    private var contentPhase: DetailContentPhase {
        guard let vm = viewModel else { return .skeleton }
        switch vm.state {
        case .idle, .loading: return .skeleton
        case .loaded: return .loaded
        case .failed: return .failed
        }
    }

    var body: some View {
        Group {
            if let vm = viewModel {
                switch vm.state {
                case .idle, .loading:
                    DetailLoadingSkeleton(reserve: .verbOnly)
                case .loaded(let md):
                    // Built ONCE and handed to both halves of the hero: the fixed `heroBackdrop`
                    // behind the scroll view paints it, and the in-scroll `HeroBand` reserves its
                    // room (and renders it on tvOS). Two instances would mean two image loads and
                    // two chances to drift.
                    let heroImage = HeroBandImage(
                        landscapeRef: md.movie.imageRef(.backdrop(index: 0)),
                        posterRef: md.movie.imageRef(.primary),
                        session: session,
                        regularWidth: idiom.usesLandscapeHeroBand
                    )
                    ScrollView {
                        // Band→ledger gap is the shared clearance token: the floor bleed washes
                        // artwork color down here, so the first text line needs more air than a
                        // plain section gap (see `HeroMetrics.floorTextClearance`).
                        VStack(alignment: .leading, spacing: HeroMetrics.floorTextClearance(idiom: idiom)) {
                            HeroBand(scroll: heroScroll, floorBleedHash: heroImage.displayedRef?.blurHash) {
                                heroImage
                            } foreground: {
                                HeroForeground(
                                    eyebrow: nil,
                                    title: HeroTitle(
                                        item: .movie(md.movie),
                                        session: session,
                                        idiom: idiom,
                                        scale: .detail
                                    )
                                ) {
                                    if let meta = vm.heroMetadata {
                                        DetailHeroMetadataRow(metadata: meta)
                                    }
                                } actions: {
                                    // "Resume" when the movie is mid-watch — the player already
                                    // resumes from the saved position; the pill just never admitted it.
                                    PrimaryPlayButton(
                                        title: vm.playButtonTitle,
                                        fillWidth: false,
                                        layoutReserveTitle: ItemPlayButtonLabel.layoutReserveTitle(for: .verbOnly)
                                    ) {
                                        vm.play()
                                    }
                                    FavoriteActionButton(toggle: vm.favoriteToggle) {
                                        Task { await vm.toggleFavorite() }
                                    }
                                    CircleGlassButton(
                                        systemImage: vm.playedToggle.systemImage,
                                        accessibilityLabel: vm.playedToggle.accessibilityLabel
                                    ) { Task { await vm.togglePlayed() } }
                                    .accessibilityAddTraits(vm.playedToggle.isSelected ? .isSelected : [])
                                }
                            }
                            .heroBandFrame(regularWidth: idiom.usesLandscapeHeroBand)
                            .barTitleHeader(barTitle)

                            // The page has exactly two sections: the hero (above) and the open
                            // ledger — overview + labeled metadata straight on the floor. The
                            // overview block is the tvOS focus/scroll target below the action row.
                            // Stays inside the tvOS title-safe region while the hero bleeds full-width.
                            if let info = vm.info {
                                DetailMetadataSection(info: info)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .tvContentInset()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, Space.s30)
                        // Dim + crossfade the page while `refresh()` re-pulls progress after
                        // playback, so the Resume label / watched check swap under the dim
                        // instead of snapping — same recipe as Home's shelves.
                        .staleWhileRevalidate(isRefreshing: vm.isRefreshing, reduceMotion: reduceMotion)
                    }
                    .scrollClipDisabled(true)
                    .heroScrollChannel(heroScroll)
                    // The hero's picture, pinned behind the scroll content. Ahead of the
                    // `heroScreenSafeArea()`/`screenFloor()` pair applied to the outer Group, so it
                    // inherits the dropped top inset and still sits in front of the floor.
                    .heroBackdrop(scroll: heroScroll, artwork: heroImage)
                    #if !os(tvOS)
                    // Hidden at rest, on once the page scrolls — see HomeView's scroll-edge
                    // note (one rule for every hero screen).
                    .scrollEdgeEffectHidden(!heroScroll.isScrolledIntoContent, for: .top)
                    .barTitle(
                        HeroText(item: .movie(md.movie), regularWidth: idiom.usesLandscapeHeroBand).title,
                        after: barTitle
                    )
                    #endif
                case .failed(let message):
                    StatusStateView.failure(vm.failureTitle, message: message)
                }
            } else {
                DetailLoadingSkeleton(reserve: .verbOnly)
            }
        }
        // iOS-only crossfade of the whole skeleton→loaded/failed swap; see `crossfadeStateSwap`.
        // Applied here, INSIDE the chrome modifiers below, so those stay on a stable outer node —
        // a phase flip must not re-fire the `.task` below or touch the pushed container's own
        // identity (this view sits under a `.navigationTransition(.zoom)` from `ItemNavigation+View`,
        // applied further out still). tvOS hard-cuts as before.
        .crossfadeStateSwap(contentPhase)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .heroScreenSafeArea()
        .screenFloor()
        // Explicit visibility ON PURPOSE (review-restored guard): an ancestor once propagated
        // `.toolbar(.hidden)` down this stack and the zoom push lost its back button — this
        // screen is a `.zoom` destination and must always keep a (transparent) system bar.
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .task {
            if viewModel == nil {
                viewModel = await app.movieDetail(itemID, on: session)
                await viewModel?.load()
            }
        }
    }

}
