import ParallaxCore
import SwiftUI
import ParallaxFeatures

// MARK: - Primitives

/// Monochrome placeholder block. The shimmer is driven once per screen by the enclosing
/// `.skeletonShimmer()` (a single shared clock), so the block itself stays static.
struct SkeletonBlock: View {
    var cornerRadius: CGFloat = Radius.tile
    var height: CGFloat? = nil

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.fill)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Paints a skeleton block over this view's LAYOUT and hides the view itself — the stub then
    /// measures whatever the real thing measures (a text line box, a control's frame) instead of a
    /// hand-copied number that's only right at one Dynamic Type size on one platform.
    func skeletonStandIn<S: Shape>(in shape: S) -> some View {
        hidden()
            .overlay { shape.fill(Color.fill) }
            .accessibilityHidden(true)
    }

    func skeletonStandIn(cornerRadius: CGFloat) -> some View {
        skeletonStandIn(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// A stub whose height IS the line box of `font` at the current Dynamic Type size and on the
/// current platform's type ramp — the fix for the whole family of hardcoded `height: 14` stubs that
/// only lined up with the real text at the iOS default size (render-measured: 30pt short at AX3).
/// Pass the SAME font the real line uses; `width` pins the bar's length, otherwise it fills.
///
/// The height source is a blank `Text` in that font, so it tracks `@ScaledMetric`/`.scaledFont`
/// call sites too — apply the modifier to the `SkeletonText` and leave `font` nil to inherit it.
struct SkeletonText: View {
    /// nil inherits the enclosing font (the `.scaledFont` hero-title case).
    var font: Font? = nil
    var width: CGFloat? = nil

    var body: some View {
        lineBox
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(width: width)
            .skeletonStandIn(cornerRadius: Radius.textLine)
    }

    // `.font(nil)` would CLEAR an inherited font rather than pass it through, so the two cases
    // are separate views instead of one optional argument.
    @ViewBuilder
    private var lineBox: some View {
        if let font {
            Text(verbatim: " ").font(font)
        } else {
            Text(verbatim: " ")
        }
    }
}

/// One shimmer sweep for an entire skeleton screen: a single GPU-animated gradient band composited
/// over `content` via `.sourceAtop` inside a `.compositingGroup()`. This mounts `content` ONCE
/// (`.mask(content)` instantiated a duplicate skeleton hierarchy) and runs the repeating sweep on
/// the CoreAnimation Render Server with zero per-frame SwiftUI updates instead of ticking a 120 fps
/// `TimelineView`. Static under Reduce Motion. Apply ONCE at the top of a skeleton screen.
struct SkeletonShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The masked subtree's width, captured via `onGeometryChange` instead of a
    /// `GeometryReader` so the overlay sizes to `content` (not the other way round) and
    /// the closure re-runs only on a real resize.
    @State private var width: CGFloat = 0
    @State private var sweeping = false

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            let band = width * StubCount.sweepBand
            content
                .overlay {
                    if width > 0 {
                        LinearGradient(gradient: .skeletonSweep, startPoint: .leading, endPoint: .trailing)
                        .frame(width: band)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .offset(x: sweeping ? width : -band)
                        .allowsHitTesting(false)
                        .blendMode(.sourceAtop)
                        .onAppear {
                            withAnimation(.skeletonSweep) {
                                sweeping = true
                            }
                        }
                        .onDisappear { sweeping = false }
                    }
                }
                .compositingGroup()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
}

extension View {
    /// Apply once at the top of a skeleton screen (not per block) — see `SkeletonShimmerModifier`.
    func skeletonShimmer() -> some View {
        modifier(SkeletonShimmerModifier())
    }
}

// MARK: - Tiles & rows

/// Placeholder identity. Skeletons feed the REAL layout containers (`MetadataRow`, `TileGrid`)
/// rather than re-implementing them, and those are generic over `Identifiable & Hashable` items —
/// this is the nothing-item that lets a placeholder row through them.
struct SkeletonItem: Identifiable, Hashable {
    let id: Int
}

/// Tile placeholder — mirrors `MediaTile`. Poster grids show the bare artwork block (0 lines);
/// tiles with an under-thumbnail caption reserve it by line count so the loading→loaded swap
/// doesn't shift the grid: 2 = filename + duration (`MediaTile.metadataRow`, the file-server video tiles
/// and episode shelves), 1 = a lone name line (`FolderBrowseCard`).
///
/// The artwork↔caption gap is nobody's constant: on iOS/iPadOS it's `MediaTile.metadataGap` (the
/// contained `TileContainedStack`), on tvOS the LOADED captioned tile is a `.borderless` button
/// lockup and the SYSTEM owns the gap — render-measured 14pt wider than the token, which drifted
/// every captioned tv row by that much (file servers, search episodes, series episode shelves). So the
/// placeholder doesn't reserve a number: at `.tv` with captions it builds the SAME composition the
/// loaded tile does and inherits the system's gap.
///
/// Reproducing that gap turned out to need two things a placeholder doesn't naturally have, both
/// isolated in the "tv lockup gap" preview at the bottom of this file:
///
/// 1. **A real `MediaThumbnail` as the artwork.** The lockup only nudges the caption when it sees an
///    IMAGE child; a `SkeletonBlock` is a Shape and gets no nudge (measured: 14pt short). So the
///    stub is the shipping thumbnail with placeholder artwork, `skeletonStandIn`-ed — the view stays
///    in the tree for the lockup to recognise, a flat bar is painted over its layout.
/// 2. **`.focusable(false)`, NOT `.disabled(true)`.** A disabled button gets no lockup either
///    (measured: the same 14pt short, even with the real thumbnail) — tvOS doesn't lay out an
///    unfocusable control's content lockup. `focusable(false)` keeps the layout and still keeps the
///    placeholder out of the focus engine, which is the actual requirement.
struct MediaTileSkeleton: View {
    var aspectRatio: CGFloat = MediaImage.poster
    var metadataLines: Int = 0

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        if idiom == .tv, metadataLines > 0 {
            // `TileLockup` is exactly what `MediaTile.Lockup` renders and `pressableTileButton()`
            // is the style every captioned tv call site wraps it in (`FileBrowseGrid`,
            // `SeriesDetailView.seasonShelf`) — so this is the loaded tile's own gap, not a copy.
            //
            // Captionless tiles (poster grids, Home shelves) stay contained: with no caption there
            // is no lockup gap to inherit, and no reason to put a control in a placeholder.
            Button {} label: {
                TileLockup(artwork: lockupArtworkStub) { captionStubs }
            }
            .pressableTileButton()
            .focusable(false)
        } else {
            // The same container `MediaTile.body` and `TileLockup`'s iOS form render, so the
            // placeholder can't drift from the loaded tile on the contained path either.
            TileContainedStack(artwork: thumbnailStub) { captionStubs }
        }
    }

    private var thumbnailStub: some View {
        SkeletonBlock(cornerRadius: Radius.tile)
            .aspectRatio(aspectRatio, contentMode: .fit)
    }

    /// The shipping thumbnail, hidden under a flat bar of its own layout — see point 1 above. Same
    /// footprint and same corner radius as `thumbnailStub`; the difference is that the tvOS lockup
    /// can see an image here.
    private var lockupArtworkStub: some View {
        MediaThumbnail(artwork: .none, aspectRatio: aspectRatio, accessibilityLabel: "")
            .skeletonStandIn(cornerRadius: Radius.tile)
    }

    /// Stub lines reserving the real `MediaTile.metadataRow`'s rendered height so the
    /// loading→loaded swap doesn't shift the grid. The spacing and the two fonts are
    /// the ones the row itself uses, and `SkeletonText` derives each bar's height from its font's
    /// line box — so the reserve tracks Dynamic Type and the tvOS ramp instead of freezing at the
    /// iOS default size.
    @ViewBuilder
    private var captionStubs: some View {
        if metadataLines > 0 {
            VStack(alignment: .leading, spacing: MediaTile.metadataLineSpacing) {
                SkeletonText(font: .tileTitle)
                if metadataLines > 1 {
                    SkeletonText(font: .tileDetail, width: StubWidth.word)
                }
            }
        }
    }
}

/// A shelf placeholder that IS the real shelf: `MetadataRow` with placeholder items and
/// `MediaTileSkeleton` for content, redacted so the header renders as a bar.
///
/// It renders the shipping container rather than a copy of it, which is the whole point — the copy
/// this replaced had drifted on every metric the tv branch later added (header→row gap 8 vs 22,
/// header type, inter-tile gap 12 vs 40), landing the tv skeleton's second shelf 95pt off the
/// loaded one (render-measured). Redaction masks the title's glyphs while "maintaining
/// their original size and shape" (`RedactionReasons.placeholder`), so the header keeps the exact
/// line box the loaded shelf's does; the tile blocks are shapes, which redaction leaves alone.
///
/// Pass the title the shelf will actually show — Home's two shelves and a season row are all known
/// strings, so the bar even lands at the right width.
struct ShelfSkeleton: View {
    let title: String
    let tileWidth: CGFloat
    var aspectRatio: CGFloat = MediaImage.landscape
    /// Under-thumbnail caption lines to reserve — see `MediaTileSkeleton.metadataLines`.
    var metadataLines: Int = 0

    @Environment(\.appIdiom) private var idiom
    @State private var rowWidth: CGFloat = 0

    /// Enough tiles to fill the row edge-to-edge plus one peeking past the trailing edge
    /// (the cue that the real shelf scrolls). Derived from the live width — `onGeometryChange`
    /// rather than a fixed count, so it fits any screen: a fixed 7 underfills an iPad in
    /// landscape and overflows an iPhone. `.up + 1` errs toward overflow, which the disabled
    /// ScrollView clips, so the row never falls short of the edge.
    private var tiles: [SkeletonItem] {
        guard rowWidth > 0 else { return (0..<StubCount.shelfTiles).map(SkeletonItem.init) }
        let gap = AppLayout.shelfTileGap(idiom: idiom)
        let count = Int((rowWidth / (tileWidth + gap)).rounded(.up)) + 1
        return (0..<count).map(SkeletonItem.init)
    }

    var body: some View {
        MetadataRow(title: title, items: tiles, tileWidth: tileWidth) { _ in
            MediaTileSkeleton(aspectRatio: aspectRatio, metadataLines: metadataLines)
        }
        .redacted(reason: .placeholder)
        .scrollDisabled(true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
    }
}

// MARK: - Screen layouts

struct HomeLoadingSkeleton: View {
    @Environment(\.appIdiom) private var idiom

    var body: some View {
        LazyVStack(alignment: .leading, spacing: AppLayout.sectionGap(idiom: idiom)) {
            // Hero placeholder bleeds full-width like the real carousel; shelves stay title-safe.
            // `heroBandFrame` rather than a bare aspect ratio: it's the same modifier the loaded
            // carousel uses, so tvOS takes the viewport-MEASURED height path there instead of a
            // width-derived band the real hero never draws.
            SkeletonBlock(cornerRadius: Radius.flat)
                .heroBandFrame(regularWidth: idiom.usesLandscapeHeroBand)
            HomeShelvesSkeleton()
        }
        .padding(.bottom, Space.s30)
        .skeletonShimmer()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

/// Home's shelf stack on its own, without the hero band. Its own type because on tvOS the band is
/// `containerRelativeFrame(.vertical)` — a full viewport — so a parity preview that includes it can
/// only ever certify the BAND; the shelves fall past the canvas bottom. The tv shelf-ramp check
/// renders this instead (see the "Home shelves skeleton ↔ loaded (tv)" preview).
struct HomeShelvesSkeleton: View {
    @Environment(\.appIdiom) private var idiom

    var body: some View {
        VStack(alignment: .leading, spacing: AppLayout.sectionGap(idiom: idiom)) {
            // The shelves Home always opens with, at the idiom's real tile width (tv is 220,
            // not iPhone's 172 — the hardcoded `HomeShelf.tileWidth` here made every tv
            // skeleton row 72pt short).
            shelf("Continue Watching")
            shelf("Next Up")
        }
        .tvContentInset()
    }

    private func shelf(_ title: String) -> some View {
        ShelfSkeleton(
            title: title,
            tileWidth: AppLayout.shelfTileWidth(idiom: idiom),
            aspectRatio: MediaImage.poster
        )
    }
}

/// Search results before they arrive: one titled section, because results always come under a title.
/// The scroll view around it, which is the results' own, sets the margins.
struct PosterGridLoadingSkeleton: View {
    let columns: Int
    let rows: Int

    var body: some View {
        TileSection(heading: SectionHeading(title: "Results")) {
            TileGridPlaceholder(rows: rows, columns: columns)
        }
        .redacted(reason: .placeholder)
        .skeletonShimmer()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading results")
    }
}

/// The library list's first-load placeholder: the loaded grid's column count, gap and all-edge
/// inset with banner-shaped blocks — but ONE flat run of cards, with no per-server section headers.
///
/// That single-section shape is the contract, and it's forced. `LibraryListView` titles its sections
/// only when the resolution yields more than one group (`[LibraryGroup].needsPerSourceTitles`), and a
/// group exists only once its source has ANSWERED: a Jellyfin server contributes one iff its live
/// `collections()` returns something visible. This placeholder is on screen exactly when no Jellyfin
/// listing is cached — `MergedLibrary.cached` returns `[]` unless one is, so `LibraryHostView` has
/// nothing to hydrate with and falls through to here — which is precisely the state where the group
/// count is still a network round trip away. The configured-source count the store hands over
/// synchronously is only an UPPER bound (a two-server config resolves to two titled sections, or to
/// one untitled one if a server is unreachable or has every library hidden), so reserving headers
/// from it would be wrong in exactly the case it exists to fix.
///
/// Consequence, made visible by the "Library list skeleton ↔ two servers" parity preview in
/// `LibraryListView`: a multi-server COLD start drops its first card row one header below the
/// placeholder's. Single-source configs (no headers at all) and every cached start are shift-free.
struct LibraryListLoadingSkeleton: View {
    @Environment(\.appIdiom) private var idiom

    var body: some View {
        // Mirror the loaded grid's column count AND spacing so the swap to real cards doesn't
        // shift them (tvOS uses the wider 40pt focus-safe gap; see `AppLayout.libraryListSpacing`).
        let columns = AppLayout.libraryListColumns(idiom: idiom)
        let gap = AppLayout.libraryListSpacing(idiom: idiom)
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns),
            spacing: gap
        ) {
            ForEach(0..<(columns * StubCount.gridRows), id: \.self) { _ in
                SkeletonBlock(cornerRadius: Radius.card)
                    .aspectRatio(MediaImage.landscape, contentMode: .fit)
            }
        }
        // Same all-edge inset as the loaded list (`LibraryListView`)
        // so the skeleton→cards swap doesn't shift.
        .padding(AppLayout.contentHMargin(idiom: idiom))
        .skeletonShimmer()
    }
}

/// Full-height library-list placeholder: column count tracks the size class and the
/// disabled `ScrollView` lets it fill the screen like the loaded grid. Shared by the
/// Library list, its bootstrap host, and the per-server task gate.
struct LibraryListLoadingPlaceholder: View {
    var body: some View {
        ScrollView {
            LibraryListLoadingSkeleton()
        }
        .scrollDisabled(true)
    }
}

/// The movie/series detail placeholder, built on the SAME containers the loaded page uses —
/// `HeroBand` + `heroBandFrame` for the band, `HeroForeground` for the bottom-anchored title/action
/// column, `HeroMetrics.floorTextClearance` for the band→ledger gap. The band and the ledger below
/// it are shift-free by construction (same frame modifier, same clearance token). INSIDE the
/// bottom-anchored column the stubs only approximate the real heights — one title line vs
/// `HeroTitle`'s two-line limit or a logo box, one subtitle bar vs the badge strip — which is
/// harmless because the column grows UPWARD from the band floor: the action row and everything
/// below it stay put while a taller real title takes the extra height. Don't over-reserve here;
/// reserving two title lines would push the action row down on every one-line title.
///
/// It used to re-implement all three by hand and had drifted off every one: an 18pt gap
/// where the page uses 30/34/48, 44pt action stubs where `ActionRow.controlHeight` is 50/52/76, and
/// a magic negative top padding standing in for the foreground's real bottom-anchored
/// placement. The band's own artwork rides `.background` because on iPhone/iPad the shipping band
/// is a transparent spacer whose picture is mounted OUTSIDE the scroll (`HeroBackdrop`) — the
/// skeleton has no picture to mount, so it fills the reserved rect instead.
struct DetailLoadingSkeleton: View {
    /// The width reserve of the page this stands in for — movie detail's pill reserves "Resume",
    /// series detail's "Resume S99 E99". Taken from the host rather than hardcoded so the stub
    /// and the pill that replaces it are the same width on BOTH pages (one shared reserve made
    /// the movie skeleton two characters wide of its own loaded pill).
    let reserve: ItemPlayButtonLabel.ReserveKind

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HeroMetrics.floorTextClearance(idiom: idiom)) {
                HeroBand {
                    // tvOS only — the band paints its own picture there.
                    SkeletonBlock(cornerRadius: Radius.flat)
                } foreground: {
                    HeroForeground(eyebrow: nil, title: titleStub) {
                        SkeletonText(font: .heroMetadata, width: StubWidth.line)
                    } actions: {
                        actionStubs
                    }
                }
                .heroBandFrame(regularWidth: idiom.usesLandscapeHeroBand)
                .background { SkeletonBlock(cornerRadius: Radius.flat) }

                VStack(alignment: .leading, spacing: Space.s8) {
                    ForEach(0..<StubCount.overviewLines, id: \.self) { i in
                        // The ledger opens with the overview paragraph — reserve ITS line box
                        // (`.detailProse`), not a fixed 14.
                        SkeletonText(font: .detailProse)
                            .padding(.trailing, Space.s40 + CGFloat(i) * Space.s16)
                    }
                }
                // The loaded detail body (overview, metadata lines) insets by
                // the shared content margin — keep the swap shift-free.
                .padding(.horizontal, AppLayout.contentHMargin(idiom: idiom))
                .tvContentInset()
            }
            .padding(.bottom, Space.s30)
            .skeletonShimmer()
        }
        .scrollDisabled(true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading details")
        // This skeleton fills a PUSHED tvOS detail screen (which drops the tab sidebar) with no
        // interactive content — keep a focus target so a Menu press during a slow load pops the
        // stack instead of suspending the app (see `tvFocusableSurface()`).
        .tvFocusableSurface()
    }

    /// The hero title's own line box: the stub wears `HeroTitle`'s own type at the detail
    /// scale rather than naming a height.
    private var titleStub: some View {
        SkeletonText()
            .heroTitleType(.detail, idiom: idiom)
            .padding(.trailing, Space.s40)
    }

    /// Play pill + two circle actions at the row's real control metrics — the pill takes its
    /// footprint from a hidden copy of `PrimaryPlayButton`'s label composition (`.headline` inside
    /// `Space.s22` insets at `ActionRow.controlHeight`), the discs from that same diameter.
    ///
    /// The pill's copy is the host's `layoutReserveTitle`, not "Play": both detail pages pass
    /// their reserve to `PrimaryPlayButton`, which ZStacks it behind the live title — so the
    /// shipping pill is ALWAYS the reserve's width, and a "Play"-wide stub slid the two discs right
    /// on load.
    @ViewBuilder
    private var actionStubs: some View {
        let diameter = ActionRow.controlHeight(idiom)
        Label(ItemPlayButtonLabel.layoutReserveTitle(for: reserve), systemImage: "play.fill")
            .font(.actionLabel)
            .padding(.horizontal, Space.s22)
            .frame(height: diameter)
            .skeletonStandIn(in: Capsule())
        Circle().fill(Color.fill).frame(width: diameter, height: diameter)
        Circle().fill(Color.fill).frame(width: diameter, height: diameter)
    }
}

/// The season shelves' placeholder — the real `MetadataRow` per season (see `ShelfSkeleton`), at
/// the idiom's episode tile width, with the tile's title + time row reserved below the still.
struct EpisodeListLoadingSkeleton: View {
    @Environment(\.appIdiom) private var idiom

    var body: some View {
        VStack(alignment: .leading, spacing: AppLayout.sectionGap(idiom: idiom)) {
            ForEach(1...StubCount.seasons, id: \.self) { season in
                // The season-row tiles carry a title + time row BELOW the
                // still (the one-text-region law moved the caption there), so the skeleton must
                // reserve those lines or the load→loaded swap jumps.
                ShelfSkeleton(
                    title: "Season \(season)",
                    tileWidth: AppLayout.seriesEpisodeTileWidth(idiom: idiom),
                    aspectRatio: MediaImage.landscape,
                    metadataLines: StubCount.tileLines
                )
            }
        }
        .skeletonShimmer()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading episodes")
    }
}

struct QuickConnectLoadingSkeleton: View {
    var body: some View {
        VStack(spacing: Space.s16) {
            SkeletonText(font: .formStatus)
                .padding(.horizontal, Space.s8)
            Text(verbatim: "000000")
                .pairingCodeType()
                .lineLimit(1)
                .minimumScaleFactor(MinimumScale.code)
                .padding(.horizontal, Space.s22)
                .padding(.vertical, Space.s16)
                .skeletonStandIn(cornerRadius: Radius.card)
            SkeletonText(font: .formStatus, width: StubWidth.line)
        }
        .skeletonShimmer()
    }
}

/// Compact pill for in-flight search refinement (replaces a trailing `ProgressView`).
struct SearchRefiningSkeleton: View {
    var body: some View {
        SkeletonText(font: .tileDetail, width: StubWidth.word)
            .skeletonShimmer()
            .padding(Space.s8)
            // Flat app-drawn chrome (matches `surfacePanel`): this pill floats over the search RESULTS
            // grid, not the player or a system bar, so Liquid Glass isn't earned here (material rule).
            .background(Color.surface, in: Capsule())
            .overlay { Capsule().hairline() }
            .padding(.top, Space.s8)
    }
}

#if DEBUG
import ParallaxJellyfin
import ParallaxCore
import ParallaxFileBrowse

// Render-verification asset for `SkeletonShimmerModifier` (GeometryReader →
// onGeometryChange): confirms the hero band + two shelves lay out and the shimmer
// overlay masks to the blocks without breaking the skeleton geometry. The sweep is
// time-driven, so a static snapshot proves layout integrity, not the animation.
#Preview("Home skeleton", traits: .fixedLayout(width: 420, height: 820)) {
    HomeLoadingSkeleton()
        .environment(\.appIdiom, .compact)
}

// MARK: - Skeleton ↔ loaded parity harness
//
// The parity guard. Every preview below puts the PLACEHOLDER in the left column and the
// REAL screen in the right, at the same width and with the same idiom injected into BOTH halves —
// a missing injection silently renders compact gaps on one side and the render certifies nothing
// (see JellyfinSearchResultsView's idiom note). Judge them with
//
//     python3 scripts/render-ruler.py --pt-width <canvas> --scan-col 0.25,0.75
//
// which prints the vertical run-lengths down one column inside each half: PASS = the first header
// / first tile run starts on the same row (±1pt) in both. Numbers from the script; read the image
// only for the qualitative "does it read as the same screen" call.

/// Side-by-side host for the parity previews — see the note above. Internal so previews in the
/// feature files (`LibraryListView`) can measure against the same harness.
struct SkeletonParity<Skeleton: View, Loaded: View>: View {
    let idiom: AppIdiom
    let columnWidth: CGFloat
    @ViewBuilder var skeleton: () -> Skeleton
    @ViewBuilder var loaded: () -> Loaded

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            column { skeleton() }
            column { loaded() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Pure black, not `Color.background`: the floor token's dark face lands one luminance
        // step above `render-ruler.py`'s background threshold, so every gap read as content and
        // the run-lengths merged. On black the gaps drop out and each header/tile edge is its
        // own run. Judge color elsewhere; this canvas exists to be measured.
        .background(.black)
        .preferredColorScheme(.dark)
    }

    private func column<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(width: columnWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            .environment(\.appIdiom, idiom)
            .clipped()
    }
}

/// Poster fixtures for the loaded halves — placeholder artwork (the `.invalid` preview session
/// fails fast), which is exactly what a shelf/grid shows before its images resolve.
private func parityMovies(_ count: Int) -> [SourcedItem] {
    (1...count).map { i in
        SourcedItem(
            item: .movie(Movie(
                id: ItemID(rawValue: "m\(i)"), title: "Movie \(i)", overview: nil, year: 2019,
                runtime: .seconds(6000), communityRating: nil, officialRating: nil, genres: [],
                primaryTag: nil, backdropTags: [], logoTag: nil, thumbTag: nil,
                userData: UserItemData(played: false, playbackPositionTicks: 0, playCount: 0, isFavorite: false)
            )),
            source: .jellyfin(.preview)
        )
    }
}

/// The loaded Home feed's shape: the hero band, then the two poster shelves at the idiom's
/// shelf tile width — the exact containers `HomeLoadingSkeleton` has to stand in for.
private struct LoadedHomeFeed: View {
    @Environment(\.appIdiom) private var idiom

    var body: some View {
        VStack(alignment: .leading, spacing: AppLayout.sectionGap(idiom: idiom)) {
            Color.artworkPlaceholder
                .heroBandFrame(regularWidth: idiom.usesLandscapeHeroBand)
            LoadedHomeShelves()
        }
        .padding(.bottom, Space.s30)
    }
}

/// The shelf half of `LoadedHomeFeed`, split off for the same reason `HomeShelvesSkeleton` is: the
/// tvOS hero band fills the viewport, so the shelf ramp (`.cardHeaderTitle` header, its `Space.s22`
/// header→row gap, the `sectionGap` shelf→shelf gap) is only measurable with the band out of frame.
private struct LoadedHomeShelves: View {
    @Environment(\.appIdiom) private var idiom

    var body: some View {
        let tiles = (0..<8).map(SkeletonItem.init)
        VStack(alignment: .leading, spacing: AppLayout.sectionGap(idiom: idiom)) {
            shelf("Continue Watching", tiles: tiles)
            shelf("Next Up", tiles: tiles)
        }
        .tvContentInset()
    }

    private func shelf(_ title: String, tiles: [SkeletonItem]) -> some View {
        MetadataRow(title: title, items: tiles, tileWidth: AppLayout.shelfTileWidth(idiom: idiom)) { _ in
            MediaTile(text: .poster("Title"), imageRef: nil, session: .preview, aspectRatio: MediaImage.poster)
        }
    }
}

/// The plain scroll shell the real screens put both states in (`HomeView`, `SeriesDetailView`),
/// and it matters here: outside a scroll the fixed canvas under-proposes, which silently
/// compresses the aspect-ratio hero band and stretches a shelf's inner scroll — measuring a
/// layout the app never draws.
private struct ScrollShell<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView { content() }.scrollDisabled(true)
    }
}

#Preview("Home skeleton ↔ loaded (compact)", traits: .fixedLayout(width: 786, height: 1320)) {
    SkeletonParity(idiom: .compact, columnWidth: 393) {
        ScrollShell { HomeLoadingSkeleton() }
    } loaded: {
        ScrollShell { LoadedHomeFeed() }
    }
}

/// BAND parity only — that's all a tv destination can show here. On tvOS `heroBandFrame` is
/// `containerRelativeFrame(.vertical)`, i.e. the whole viewport, so both halves render the band and
/// nothing else; the shelves start below the canvas. What it certifies (render-measured: band top
/// 60.2pt, height 1319.7pt, identical in both halves) is that the placeholder band and the loaded
/// carousel take the same viewport-measured path. For the shelf ramp use the next preview.
#Preview("Home skeleton ↔ loaded (tv)", traits: .fixedLayout(width: 1920, height: 1440)) {
    SkeletonParity(idiom: .tv, columnWidth: 960) {
        ScrollShell { HomeLoadingSkeleton() }
    } loaded: {
        ScrollShell { LoadedHomeFeed() }
    }
}

/// The shelf half of the tv Home check, with the viewport-filling band out of frame — the only way
/// to see the tvOS shelf ramp the band otherwise pushes off the canvas. PASS = each shelf's header
/// bar and its first tile start on the same row in both halves, which is what makes
/// `MetadataRow`'s tv branch (`.cardHeaderTitle` header, `Space.s22` header→row gap) and the
/// `sectionGap` shelf→shelf gap a contract rather than an inference.
#Preview("Home shelves skeleton ↔ loaded (tv)", traits: .fixedLayout(width: 1920, height: 900)) {
    SkeletonParity(idiom: .tv, columnWidth: 960) {
        ScrollShell { HomeShelvesSkeleton().skeletonShimmer() }
    } loaded: {
        ScrollShell { LoadedHomeShelves() }
    }
}

/// Both halves in the SEARCH screen's own scroll shell — `JellyfinSearchView` owns the margins for
/// the skeleton and the results alike, so the parity check has to include them.
private struct SearchShell<Content: View>: View {
    @Environment(\.appIdiom) private var idiom
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView { content() }
            .scrollDisabled(true)
            .contentMargins(.horizontal, AppLayout.contentHMargin(idiom: idiom), for: .scrollContent)
            .contentMargins(.vertical, AppLayout.searchContentVMargin(idiom: idiom), for: .scrollContent)
    }
}

#Preview("Search skeleton ↔ results", traits: .fixedLayout(width: 786, height: 700)) {
    NavigationStack {
        SkeletonParity(idiom: .compact, columnWidth: 393) {
            SearchShell { PosterGridLoadingSkeleton(columns: 3, rows: 2) }
        } loaded: {
            SearchShell {
                JellyfinSearchResultsView(results: AggregatedSearchResults(movies: parityMovies(6)))
            }
        }
    }
    .environment(PlaybackPresenter(clock: ContinuousClock()))
}

/// The detail page's loaded shape, staged like `HeroBand`'s "floor clearance" previews: band,
/// bottom-anchored hero foreground, then the ledger's first text a `floorTextClearance` below.
private struct LoadedDetailPage: View {
    @Environment(\.appIdiom) private var idiom

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HeroMetrics.floorTextClearance(idiom: idiom)) {
                HeroBand {
                    Color.artworkPlaceholder
                } foreground: {
                    HeroForeground(
                        eyebrow: nil,
                        title: HeroTitle(
                            title: "Orbital", logoRef: nil, session: .preview,
                            idiom: idiom, usesLogo: false, scale: .detail
                        )
                    ) {
                        Text("2024 · 1h 52m · PG-13")
                            .font(.heroMetadata)
                            .foregroundStyle(.white)
                    } actions: {
                        // The reserve is what makes this a parity check: both shipping detail
                        // pages pass one, so the loaded pill is reserve-wide no matter what the
                        // live title says. Dropping it here let a "Play"-wide skeleton stub pass
                        // a render it should have failed. This fixture is a MOVIE, so it takes
                        // the movie reserve — the same one the skeleton half is given.
                        PrimaryPlayButton(
                            title: "Play",
                            fillWidth: false,
                            layoutReserveTitle: ItemPlayButtonLabel.layoutReserveTitle(for: .verbOnly)
                        ) { }
                        CircleGlassButton(systemImage: "heart", accessibilityLabel: "Favorite") { }
                        CircleGlassButton(systemImage: "checkmark", accessibilityLabel: "Mark Watched") { }
                    }
                }
                .heroBandFrame(regularWidth: idiom.usesLandscapeHeroBand)
                .background { Color.artworkPlaceholder }

                Text("A crew on humanity's last orbital station races to prevent a cascade failure before re-entry, rationing oxygen while the ground crew fights to reach them in time.")
                    .font(.detailProse)
                    .foregroundStyle(Color.label)
                    .padding(.horizontal, AppLayout.contentHMargin(idiom: idiom))
                    .tvContentInset()
            }
            .padding(.bottom, Space.s30)
        }
        .scrollDisabled(true)
    }
}

#Preview("Detail skeleton ↔ hero (compact)", traits: .fixedLayout(width: 786, height: 1000)) {
    SkeletonParity(idiom: .compact, columnWidth: 393) {
        DetailLoadingSkeleton(reserve: .verbOnly)
    } loaded: {
        LoadedDetailPage()
    }
}

#Preview("Detail skeleton ↔ hero (regular)", traits: .fixedLayout(width: 2048, height: 1000)) {
    SkeletonParity(idiom: .regular, columnWidth: 1024) {
        DetailLoadingSkeleton(reserve: .verbOnly)
    } loaded: {
        LoadedDetailPage()
    }
}

/// The season shelves — the ONLY skeleton that combines the redacted header with `SkeletonText`
/// caption stubs, so it's where a double-draw would show (a redaction placeholder painted UNDER
/// the stub's own bar). Each tile must show exactly two caption bars, and the tile tops must match
/// the loaded shelf's.
/// The loaded season shelves, wrapped exactly as `SeriesDetailView.seasonShelf` wraps them —
/// `Button { } label: { tile.lockup() }.pressableTileButton()`. The wrapper is the whole point on
/// tvOS: that `.borderless` style owns the thumbnail↔caption gap there, so an unwrapped `MediaTile`
/// in the loaded half would measure a tile the app never draws (it resolves to the contained form
/// on iOS either way, so the compact check is unchanged by it).
private struct LoadedEpisodeShelves: View {
    @Environment(\.appIdiom) private var idiom

    var body: some View {
        let episodes = (0..<StubCount.shelfTiles).map(SkeletonItem.init)
        VStack(alignment: .leading, spacing: AppLayout.sectionGap(idiom: idiom)) {
            ForEach(1...StubCount.seasons, id: \.self) { season in
                MetadataRow(
                    title: "Season \(season)",
                    items: episodes,
                    tileWidth: AppLayout.seriesEpisodeTileWidth(idiom: idiom)
                ) { _ in
                    Button {} label: {
                        MediaTile(
                            text: .underArt("E3 · The One With the Embryos", leading: "22 min left", trailing: nil),
                            artwork: .none,
                            aspectRatio: MediaImage.landscape
                        )
                        .lockup()
                    }
                    .pressableTileButton()
                }
            }
        }
    }
}

#Preview("Episode shelves skeleton ↔ loaded", traits: .fixedLayout(width: 1180, height: 900)) {
    SkeletonParity(idiom: .compact, columnWidth: 590) {
        ScrollShell { EpisodeListLoadingSkeleton() }
    } loaded: {
        ScrollShell { LoadedEpisodeShelves() }
    }
}

/// The tv twin — the second captioned-tile surface (after the file-server wall) where the `.borderless`
/// lockup, not `MediaTile.metadataGap`, sets the thumbnail↔caption gap. PASS = both shelves' header
/// bars, first tiles AND second-shelf tops line up, which is only true because
/// `MediaTileSkeleton` builds its tv placeholder through the same lockup the loaded tile uses.
#Preview("Episode shelves skeleton ↔ loaded (tv)", traits: .fixedLayout(width: 1920, height: 900)) {
    SkeletonParity(idiom: .tv, columnWidth: 960) {
        ScrollShell { EpisodeListLoadingSkeleton() }
    } loaded: {
        ScrollShell { LoadedEpisodeShelves() }
    }
}

// MARK: - tvOS lockup-gap diagnostic

/// The evidence behind `MediaTileSkeleton`'s tv branch, kept as a permanent asset because the two
/// conditions it isolates are invisible in the source and unguessable from the docs. Render on a
/// tvOS destination and measure the tile bottoms with
/// `python3 scripts/render-ruler.py --pt-width 1400 --scan-col 0.07,0.28,0.49,0.70`
/// (each tile is on a red ground, so its run IS its layout bounds).
///
/// Measured 2026-08-28, tvOS destination, 260pt-wide landscape tiles:
///   A loaded tile, enabled ..................................... bottom y=336px  ← reference
///   B stand-in `MediaThumbnail` + stubs, `.focusable(false)` ... bottom y=336px  ✅ what ships
///   C overlaid `MediaThumbnail` + stubs, `.focusable(false)` ... bottom y=336px
///   D `SkeletonBlock` artwork + stubs, `.focusable(false)` ..... bottom y=321px  ❌ 14pt short
///
/// D is the shape the skeleton used to have: no image child, so tvOS applies no caption lockup.
/// A fifth variant, B with `.disabled(true)` instead of `.focusable(false)`, also lands at 321 —
/// which is why the placeholder refuses focus rather than disabling itself.
#Preview("tv lockup gap · skeleton compositions", traits: .fixedLayout(width: 1400, height: 400)) {
    let stubs = VStack(alignment: .leading, spacing: MediaTile.metadataLineSpacing) {
        SkeletonText(font: .tileTitle)
        SkeletonText(font: .tileDetail, width: StubWidth.word)
    }
    let art = MediaThumbnail(
        artwork: .none, aspectRatio: MediaImage.landscape, accessibilityLabel: ""
    )
    return HStack(alignment: .top, spacing: 20) {
        // A — the loaded tile: the number the rest have to match.
        Button {} label: {
            MediaTile(
                text: .underArt("Big Buck Bunny.mkv", leading: "1.4 GB", trailing: "9 min"), artwork: .none,
                aspectRatio: MediaImage.landscape
            )
            .lockup()
        }
        .pressableTileButton().frame(width: 260).background(.red)
        // B — what `MediaTileSkeleton` builds.
        Button {} label: {
            TileLockup(artwork: art.skeletonStandIn(cornerRadius: Radius.tile)) { stubs }
        }
        .pressableTileButton().focusable(false).frame(width: 260).background(.red)
        // C — the same thumbnail covered rather than hidden (also correct; B reuses the shared
        // `skeletonStandIn` idiom and paints no chrome through the cover).
        Button {} label: {
            TileLockup(
                artwork: art.overlay {
                    RoundedRectangle(cornerRadius: Radius.tile, style: .continuous).fill(Color.fill)
                }
            ) { stubs }
        }
        .pressableTileButton().focusable(false).frame(width: 260).background(.red)
        // D — a Shape for artwork: the lockup sees no image and the caption doesn't move.
        Button {} label: {
            TileLockup(
                artwork: SkeletonBlock(cornerRadius: Radius.tile)
                    .aspectRatio(MediaImage.landscape, contentMode: .fit)
            ) { stubs }
        }
        .pressableTileButton().focusable(false).frame(width: 260).background(.red)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(.top, 20)
    .background(.black)
    .environment(\.appIdiom, .tv)
    .preferredColorScheme(.dark)
}
#endif
