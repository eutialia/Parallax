import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// The Home hero's PICTURE — the crossfading artwork, and nothing else. Handed to the screen's
/// `heroBackdrop` (iPhone/iPad, where it paints behind the scroll view) and to `HomeHeroCarousel`
/// (which forwards it to `HeroBand`, the mount that renders it on tvOS). Exactly one of those two
/// mounts it on any platform, so the images load once.
struct HomeHeroArtwork: View {
    /// Source-tagged, because the hero mixes servers: each page's artwork must resolve against the
    /// server the entry actually came from.
    let entries: [SourcedHeroEntry]
    let carousel: HomeHeroCarouselState
    let regularWidth: Bool

    var body: some View {
        // Home builds this before it knows whether the feed has heroes (the screen gates the mount
        // separately), and the carousel's modular indexing divides by the entry count.
        if !entries.isEmpty {
            CrossfadeArtwork(
                evenEntry: entries[wrapping: carousel.evenPage],
                oddEntry: entries[wrapping: carousel.oddPage],
                oddOpacity: carousel.oddSlotOpacity,
                regularWidth: regularWidth
            )
        }
    }
}

/// Home hero — an Apple-TV-style crossfade carousel. This is the hero's IN-SCROLL half: the
/// foreground column, the page dots and the pan gesture, over the band-tall spacer `HeroBand`
/// reserves. The picture is `HomeHeroArtwork`, mounted by the screen's `heroBackdrop` on
/// iPhone/iPad and by `HeroBand` on tvOS.
///
/// The foreground's behaviour mirrors the Apple TV app — stateful, not distance-based, and it
/// leans on SwiftUI's own transitions rather than a hand-rolled crossfade:
///  • the moment a drag *begins* (any travel) the foreground is removed → it fades out;
///    releasing re-inserts the settled page → it fades back in. A binary hide-while-dragging.
///  • auto-advance keeps it shown but changes its `.id`, so the page change is a crossfade
///    (incoming over outgoing) with no hide.
///
/// Infinite both ways via modular indexing; native dots + pill in `HeroPageIndicator`.
struct HomeHeroCarousel: View {
    /// Source-tagged, because the hero mixes servers: each page's title logo and play target must
    /// resolve against the server the entry actually came from.
    let entries: [SourcedHeroEntry]
    let viewModel: HomeViewModel
    /// Page state, owned by `HomeView` so the fixed backdrop and this in-scroll half share it.
    let carousel: HomeHeroCarouselState
    /// Scroll channel from the Home `ScrollView`'s geometry, held as a reference type so a
    /// per-frame write invalidates ONLY the hero's transform wrappers and never this carousel's
    /// foreground. `adjustment` is signed: positive = pull-down rubber-band (stretchy zoom),
    /// negative = scrolled into the feed (half-speed parallax lag), 0 at rest.
    let scroll: HeroScrollState
    /// The SAME picture the screen's `heroBackdrop` paints. Passed through to `HeroBand`, which
    /// renders it on tvOS and ignores it on iPhone/iPad — see `HeroBand`'s `artwork` slot.
    let artwork: HomeHeroArtwork

    @Environment(PlaybackPresenter.self) private var playback
    @Environment(\.appIdiom) private var idiom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prefersReducedResourceUsage) private var prefersReducedResourceUsage
    @Environment(\.isHomeTabActive) private var isHomeTabActive

    // Pauses the auto-advance timer when the hero is scrolled completely off screen.
    @State private var isIndicatorVisible = true

    // Tracks whether the next-chevron specifically holds focus, so a right-press only advances the
    // carousel when the chevron is focused — never on the ordinary Play↔Favorite↔chevron focus
    // hops. tvOS-only; inert on iOS (the chevron + `.focused` below are tvOS-gated).
    @FocusState private var chevronFocused: Bool
    #if !os(tvOS)
    // Measured via `onGeometryChange` instead of wrapping the whole band in `GeometryReader`, so
    // `HeroBand` stays out of `GeometryReaderLayout` on both platforms (and tvOS measures nothing).
    @State private var bandWidth: CGFloat = 0
    #endif

    private var regularWidth: Bool { idiom.usesLandscapeHeroBand }
    private var count: Int { entries.count }

    private func panChanged(translationX: CGFloat, width: CGFloat) {
        // Hide the foreground the moment the drag begins; release fades the page back in.
        if !carousel.isDragging {
            withAnimation(reduceMotion ? nil : .chromeToggle) { carousel.beginDragging() }
        }
        carousel.drag(translationX: Double(translationX), width: Double(width))
    }

    /// Settle on `target`: spring the artwork there, and show the foreground for that page —
    /// re-inserting it after a drag (fade in) or crossfading its `.id` on auto-advance.
    private func commit(to target: Int) {
        // Reduce Motion: jump the artwork and swap the foreground instantly — the full-bleed crossfade
        // is the largest motion on Home, so it must not animate (mirrors the parallax/pill gating).
        withAnimation(reduceMotion ? nil : .organicSettle) { carousel.settleArtwork(on: target) }
        withAnimation(reduceMotion ? nil : .contentSwap) { carousel.showPage(target) }
    }

    /// BlurHash of the SETTLED page's hero image, feeding the band's floor bleed. Tracks
    /// `displayedPage` (like the foreground and dots), not the continuous crossfade `position` —
    /// the bleed swaps with its own crossfade on settle (`HeroFloorBleed`'s `.id`/`.transition`).
    private var displayedBleedHash: String? {
        guard count > 0 else { return nil }
        return entries[carousel.page(of: count)].entry.presentation.heroArtwork(regularWidth: regularWidth).ref?.blurHash
    }

    var body: some View {
        content
            .heroBandFrame(regularWidth: regularWidth)
            #if !os(tvOS)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { bandWidth = $0 }
            #endif
            // HeroForeground's action-row section (Play/Favorite/chevron) only spans its intrinsic
            // width, ending well short of the full 1920pt canvas — so pressing Up from a Continue
            // Watching tile at column index ≥ 2 (0-based) finds no focusable candidate in line above
            // it, a dead press. Wrapping this node — the full-width band `.heroBandFrame` just
            // stretched to `.infinity` — gives the focus engine a full-width target that diverts Up
            // from ANY column into the nearest inner focusable. Nesting is legal, but `focusSection()`
            // has no "landing preference" — entry into a section is purely geometric-nearest, so which
            // control actually catches the diverted Up depends on the focused tile's column: it likely
            // lands the chevron (the rightmost control) rather than Play for shelf columns nearer the
            // trailing edge. That directional landing was evaluated on device and accepted. The action
            // row DOES now carry a default-focus pin on Play (`HeroForeground`'s focus scope +
            // `PrimaryPlayButton.tvPrefersDefaultFocus`), but that governs only DEFAULT-focus
            // resolution on screen open — user-directed Up presses still land geometric-nearest.
            // Same structural fix, same reasoning as `LibraryHeaderControls`'s full-width
            // section (device-verified there) — only the "lands on Play" claim was wrong.
            .tvFocusSection()
            // Compare ids (not entries) so a favorite toggle doesn't reset the page; a changed entry
            // set snaps back to the first page. `initial: true` because the page state now outlives
            // this view (it's hoisted to HomeView for the split hero): a hero-less interlude
            // (emptied feed, failure state) unmounts the carousel WITHOUT clearing the state, and a
            // later remount must not open on the previous feed's page.
            .onChange(of: entries.map(\.id), initial: true) {
                carousel.reset()
            }
    }

    private var content: some View {
        // On iPhone/iPad `HeroBand` contributes only the band-tall spacer this foreground sits in —
        // the picture is the screen's `heroBackdrop`, behind the scroll view. On tvOS the same call
        // renders `artwork` in place and applies the scroll effects to it.
        HeroBand(scroll: scroll, floorBleedHash: displayedBleedHash) {
            artwork
        } foreground: {
            // FOREGROUND-BOUND transition: hidden while dragging (removed → fades out); on a
            // settled page change the action row stays mounted at a stable identity (preserving
            // Liquid Glass on iOS/iPadOS and focus on tvOS) while `HeroForeground` crossfades only
            // the non-focusable copy block above it.
            if !carousel.isDragging {
                foregroundLayer(page: carousel.displayedPage)
                    .transition(.opacity)
            }
        }
        // BAND-WRAPPING chrome: the page dots as a bottom overlay (the gesture/move-command below
        // are the other band-wrapping pieces). One inset rule per idiom (`pageIndicatorBottomInset`)
        // so the dots sit a consistent, comfortable clearance above the band's bottom edge on every
        // platform instead of iPhone jamming them against the poster's bottom seam.
        .overlay(alignment: .bottom) {
            HeroPageIndicator(
                numberOfPages: count,
                currentPage: carousel.page(of: count),
                autoAdvanceInterval: HeroMetrics.pageSeconds,
                isPaused: carousel.isDragging
                    || prefersReducedResourceUsage
                    || playback.isPlayerPresent
                    || !isHomeTabActive
                    || !isIndicatorVisible,
                reduceMotion: reduceMotion,
                onAdvance: { commit(to: carousel.displayedPage + 1) }
            )
            .frame(maxWidth: .infinity)
            .padding(.bottom, HeroMetrics.pageIndicatorBottomInset(idiom: idiom))
            .onScrollVisibilityChange(threshold: HeroMetrics.visibleSliver) { isIndicatorVisible = $0 }
        }
        .contentShape(Rectangle())
        // A horizontal-only UIKit pan: vertical swipes fall through to the Home ScrollView,
        // taps fall through to the Play/Favorite buttons. (A SwiftUI DragGesture can't do
        // both inside a ScrollView on iOS 18+.) No-op for a lone item.
        #if !os(tvOS)
        .gesture(
            HorizontalPanGesture(
                onChanged: { panChanged(translationX: $0, width: bandWidth) },
                onEnded: { commit(to: carousel.endDrag(translationX: Double($0), velocityX: Double($1), width: Double(bandWidth))) },
                isEnabled: viewModel.heroPages
            )
        )
        #endif
        #if os(tvOS)
        // Advance ONLY on a right-press while the next-chevron itself is focused (`chevronFocused`).
        // Without that gate, a right-press at the rightmost focusable falls through here regardless,
        // so any sequence ending on the chevron could page; gating on the chevron's own focus makes
        // "move the carousel" mean exactly "focused chevron + right-click" and nothing else. Ordinary
        // Play↔Favorite↔chevron focus hops are consumed by focus navigation and never reach here.
        // Left is deliberately unhandled (from Play it reveals the `.sidebarAdaptable` sidebar);
        // forward-only by design (auto-advance still cycles); up/down fall through to the shelves.
        .onMoveCommand { direction in
            guard viewModel.heroPages, direction == .right, chevronFocused else { return }
            commit(to: carousel.displayedPage + 1)
        }
        #endif
    }

    @ViewBuilder
    private func foregroundLayer(page: Int) -> some View {
        let sourced = entries[wrapping: page]
        let entry = sourced.entry
        let item = entry.presentation
        // Every page resolves ITS OWN server: the hero mixes servers, so a screen-level session
        // would bind page 2's artwork and play target to page 1's host and token.
        if let session = sourced.jellyfinSession {
            // Placement (readable column + insets) and the action-row focus section now live in
            // `HeroBand`/`HeroForeground`; this just binds the slots for the settled page. Passing
            // `copyIdentity: page` on every platform crossfades the non-focusable copy via GPU
            // opacity while keeping the action row (Liquid Glass + tvOS focus) mounted — and avoids
            // SwiftUI's `InterpolatedDisplayList<ResolvedStyledText>` morphing in-place text on tvOS.
            let text = HeroText(entry: entry, regularWidth: regularWidth)
            HeroForeground(
                eyebrow: text.eyebrow,
                title: HeroTitle(text: text, session: session, idiom: idiom, scale: .home),
                copyIdentity: page
            ) {
                switch text.subtitle {
                case .overview(let overview):
                    AdaptiveHeroOverview(text: overview)
                case .metadata(let meta):
                    Text(meta)
                        .font(.cardHeaderSubtitle)
                        .foregroundStyle(Color.onArt)
                        // Same contour as the overview it stands in for (bare wide band).
                        .heroTypeContour(idiom: idiom)
                case nil:
                    EmptyView()
                }
            } actions: {
                PrimaryPlayButton(
                    title: entry.playButtonTitle,
                    fillWidth: false,
                    layoutReserveTitle: viewModel.heroPlayReserveTitle
                ) {
                    playback.play(entry.playTarget, in: session)
                }
                FavoriteActionButton(toggle: FavoriteToggle(isFavorite: item.userData.isFavorite)) {
                    Task { await viewModel.toggleFavorite(for: item.id, source: sourced.source.sourceID) }
                }
                #if os(tvOS)
                // The forward pager affordance — the RIGHTMOST focusable in the action row. A bare
                // chevron at rest (`bareUntilFocused`); on focus it lights up to the same white platter
                // + lift as Favorite. Select advances; so does a right-press, but ONLY because the
                // chevron is the focused control — `onMoveCommand` below gates on `chevronFocused`, so a
                // right-press during ordinary Play→Favorite→chevron navigation never pages. There is no
                // left/previous counterpart by design (left from Play just reveals the sidebar). Shown
                // only for a real carousel.
                if viewModel.heroPages {
                    CircleGlassButton(
                        systemImage: "chevron.right",
                        accessibilityLabel: HomeViewModel.heroNextPageLabel,
                        bareUntilFocused: true
                    ) {
                        commit(to: carousel.displayedPage + 1)
                    }
                    .focused($chevronFocused)
                }
                #endif
            }
            .padding(.bottom, HeroMetrics.pagedForegroundLift(idiom: idiom))
        }
    }
}

/// Full-bleed artwork for one hero item — the crossfading layers inside `CrossfadeArtwork`,
/// which stacks two of these. The under-bar bleed is owned by `HeroBackdrop`.
private struct HeroArtwork: View {
    /// Source-tagged so each page fetches from ITS server. A hero mixing two servers with one
    /// screen-level session would request page 2's backdrop from page 1's host and token.
    let sourced: SourcedHeroEntry
    let regularWidth: Bool

    private var artwork: (ref: ImageRef?, kind: ImageKind) {
        sourced.entry.presentation.heroArtwork(regularWidth: regularWidth)
    }

    var body: some View {
        if let session = sourced.jellyfinSession {
            MediaImage(
                jellyfin: artwork.ref,
                session: session,
                maxWidth: ImageWidth.heroBackdrop,
                aspectRatio: HeroMetrics.bandAspectRatio(regularWidth: regularWidth),
                style: .fill
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
    }
}

/// Just the artwork crossfade. Two parity-pinned slots (`evenEntry` underneath, `oddEntry` on
/// top) let CoreAnimation interpolate `oddOpacity` directly on the GPU during `withAnimation`
/// settles with zero per-frame `body` evaluations and zero settle-frame slot swaps — while live
/// finger drags update `oddOpacity` synchronously via `HomeHeroCarouselState`.
private struct CrossfadeArtwork: View {
    let evenEntry: SourcedHeroEntry
    let oddEntry: SourcedHeroEntry
    let oddOpacity: Double
    let regularWidth: Bool

    var body: some View {
        ZStack {
            HeroArtwork(sourced: evenEntry, regularWidth: regularWidth)
            HeroArtwork(sourced: oddEntry, regularWidth: regularWidth)
                .opacity(oddOpacity)
        }
    }
}

private extension Array {
    /// Index wrapped into bounds for the infinite carousel. Caller guarantees a non-empty array.
    subscript(wrapping index: Int) -> Element { self[((index % count) + count) % count] }
}

// MARK: - Preview harness

#if DEBUG
/// Permanent diagnostic for the carousel's PAGE-DOT placement — the real carousel needs a
/// `Session`, so this rebuilds the band's bottom chrome over a mock backdrop + the actual action
/// row (Play pill + Favorite) so the dots' clearance above the band's bottom edge can be judged in
/// pixels. The fixed-layout canvas IS the 2:3 poster band, so the canvas bottom == the band's
/// bottom edge (the seam where the hero meets the shelves on iPhone). `.fixedLayout` defaults the
/// idiom to `.compact`, which is exactly the case that was jamming the dots against that seam.
#Preview("Home hero · pager chrome (compact)", traits: .fixedLayout(width: 393, height: 590)) {
    // Mirrors the shipping split: the picture is a fixed backdrop behind the scroll surface, the
    // foreground and dots ride the band-tall spacer in front of it.
    let art = LinearGradient(
        colors: [Color(red: 0.16, green: 0.10, blue: 0.28),
                 Color(red: 0.46, green: 0.20, blue: 0.30)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    return HeroBand {
        art
    } foreground: {
        VStack(alignment: .leading, spacing: Space.s12) {
            HeroEyebrowLabel(text: "FEATURED")
            Text("Orbital Decay")
                .scaledFont(32, relativeTo: .largeTitle, weight: .heavy)
                .foregroundStyle(.white)
            Text("A crew on humanity's last orbital station races to prevent a cascade failure.")
                .font(.notice)
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(2)
            HStack(spacing: ActionRow.gap) {
                PrimaryPlayButton(title: "Play", fillWidth: false) {}
                CircleGlassButton(systemImage: "heart", accessibilityLabel: "Favorite") {}
            }
            .padding(.top, Space.s8)
        }
    }
    .heroBandFrame(regularWidth: false)
    .overlay(alignment: .bottom) {
        HeroPageIndicator(
            numberOfPages: 5, currentPage: 1, autoAdvanceInterval: HeroMetrics.pageSeconds,
            isPaused: false, reduceMotion: false, onAdvance: {}
        )
        .frame(maxWidth: .infinity)
        .padding(.bottom, HeroMetrics.pageIndicatorBottomInset(idiom: .compact))
    }
    .heroBackdrop(scroll: nil, artwork: art)
}
#endif
