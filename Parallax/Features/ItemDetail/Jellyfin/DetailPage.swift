import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// A movie's or a show's page: the picture with its name, facts and buttons, then whatever the
/// screen puts below.
struct DetailPage<Buttons: View, Details: View>: View {
    let phase: DetailPhase
    let isRefreshing: Bool
    let session: Session
    /// Whose Play button the loading page stands in for.
    let reserve: ItemPlayButtonLabel.ReserveKind
    @ViewBuilder let buttons: () -> Buttons
    @ViewBuilder let details: () -> Details

    var body: some View {
        Group {
            switch phase {
            case .loading:
                DetailPagePlaceholder(reserve: reserve)
            case .loaded(let header):
                LoadedDetailPage(
                    header: header, isRefreshing: isRefreshing, session: session,
                    buttons: buttons, details: details
                )
            case .failed(let title, let message):
                StatusStateView.failure(title, message: message)
            }
        }
        .crossfadeStateSwap(stage)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .heroScreenSafeArea()
        .screenFloor()
        // The zoom push loses its back button if a screen above hides its bar, so this says so itself.
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
    }

    private enum Stage { case loading, loaded, failed }

    /// The phase without what it holds: a favorite changes the header, and must not fade the page.
    private var stage: Stage {
        switch phase {
        case .loading: .loading
        case .loaded: .loaded
        case .failed: .failed
        }
    }
}

private struct LoadedDetailPage<Buttons: View, Details: View>: View {
    let header: DetailHeader
    let isRefreshing: Bool
    let session: Session
    @ViewBuilder let buttons: () -> Buttons
    @ViewBuilder let details: () -> Details

    @Environment(\.appIdiom) private var idiom
    @State private var scroll = HeroScrollState()
    @State private var barTitle = BarTitleReveal()

    var body: some View {
        let text = HeroText(item: header.item, regularWidth: idiom.usesLandscapeHeroBand)
        // One view for both: on iPhone and iPad the backdrop draws it, on Apple TV the band does.
        let picture = HeroBandImage(
            landscapeRef: header.backdrop,
            posterRef: header.poster,
            session: session,
            regularWidth: idiom.usesLandscapeHeroBand
        )
        ScrollView {
            VStack(alignment: .leading, spacing: HeroMetrics.floorTextClearance(idiom: idiom)) {
                HeroBand(scroll: scroll, floorBleedHash: picture.displayedRef?.blurHash) {
                    picture
                } foreground: {
                    HeroForeground(
                        eyebrow: nil,
                        title: HeroTitle(text: text, session: session, idiom: idiom, scale: .detail)
                    ) {
                        if let metadata = header.metadata {
                            DetailHeroMetadataRow(metadata: metadata)
                        }
                    } actions: {
                        buttons()
                    }
                }
                .heroBandFrame(regularWidth: idiom.usesLandscapeHeroBand)
                .barTitleHeader(barTitle)

                VStack(alignment: .leading, spacing: AppLayout.sectionGap(idiom: idiom)) { details() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tvContentInset()
            }
            .padding(.bottom, Space.s30)
            .staleWhileRevalidate(isRefreshing: isRefreshing)
        }
        .scrollClipDisabled(true)
        .heroScrollChannel(scroll, regularWidth: idiom.usesLandscapeHeroBand)
        .heroBackdrop(scroll: scroll, artwork: picture)
        .heroTopScrollEdgeEffect(scroll: scroll)
        #if !os(tvOS)
        .barTitle(text.title, after: barTitle)
        #endif
    }
}

/// The page before it has loaded, in the same band and column. The column stands on the band's
/// floor and grows upward, so a two-line name or a logo moves nothing under it.
private struct DetailPagePlaceholder: View {
    let reserve: ItemPlayButtonLabel.ReserveKind

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HeroMetrics.floorTextClearance(idiom: idiom)) {
                HeroBand {
                    SkeletonBlock(cornerRadius: Radius.flat)
                } foreground: {
                    HeroForeground(eyebrow: nil, title: title) {
                        SkeletonText(font: .heroMetadata, width: StubWidth.line)
                    } actions: {
                        buttons
                    }
                }
                .heroBandFrame(regularWidth: idiom.usesLandscapeHeroBand)
                // Only on Apple TV does the band draw the picture it is given.
                .background { SkeletonBlock(cornerRadius: Radius.flat) }

                VStack(alignment: .leading, spacing: Space.s8) {
                    ForEach(0..<StubCount.overviewLines, id: \.self) { line in
                        SkeletonText(font: .detailProse)
                            .padding(.trailing, Space.s40 + CGFloat(line) * Space.s16)
                    }
                }
                .padding(.horizontal, AppLayout.contentHMargin(idiom: idiom))
                .tvContentInset()
            }
            .padding(.bottom, Space.s30)
            .skeletonShimmer()
        }
        .scrollDisabled(true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading details")
        // With nothing to focus, Menu would leave the app and not the page.
        .tvFocusableSurface()
    }

    private var title: some View {
        SkeletonText()
            .heroTitleType(.detail, idiom: idiom)
            .padding(.trailing, Space.s40)
    }

    @ViewBuilder
    private var buttons: some View {
        HeroPlayButton(title: "Play", longestTitle: ItemPlayButtonLabel.layoutReserveTitle(for: reserve)) {}
            .skeletonStandIn(in: Capsule())
        HeroToggleButton(toggle: .favorite(false)) {}.skeletonStandIn(in: Circle())
        // Only a movie has the watched button.
        if reserve == .verbOnly {
            HeroToggleButton(toggle: .played(false)) {}.skeletonStandIn(in: Circle())
        }
    }
}

#if DEBUG
/// The page loading and loaded, side by side: the buttons and the first line have to land where
/// their placeholders are.
private struct DetailPageCatalog: View {
    private let header = DetailHeader(movie: Movie(
        id: ItemID(rawValue: "m"), title: "Orbital", overview: nil, year: 2024, runtime: .seconds(6720),
        communityRating: 7.9, officialRating: "PG-13", genres: [],
        primaryTag: nil, backdropTags: [], logoTag: nil, thumbTag: nil,
        userData: UserItemData(played: false, playbackPositionTicks: 0, playCount: 0, isFavorite: false)
    ))

    var body: some View {
        HStack(spacing: 0) {
            page(.loading)
            page(.loaded(header))
        }
    }

    private func page(_ phase: DetailPhase) -> some View {
        NavigationStack {
            DetailPage(phase: phase, isRefreshing: false, session: .preview, reserve: .verbOnly) {
                HeroPlayButton(title: "Play", longestTitle: ItemPlayButtonLabel.layoutReserveTitle(for: .verbOnly)) {}
                HeroToggleButton(toggle: .favorite(false)) {}
                HeroToggleButton(toggle: .played(true)) {}
            } details: {
                DetailMetadataSection(info: .preview)
            }
        }
    }
}

#Preview("Detail page") {
    DetailPageCatalog()
}

#Preview("Detail page · failed") {
    NavigationStack {
        DetailPage(
            phase: .failed(title: "Couldn’t Load This Title", message: "Couldn’t find your server."),
            isRefreshing: false, session: .preview, reserve: .verbOnly
        ) {} details: {}
    }
}
#endif
