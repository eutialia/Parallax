import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

// MARK: - Detail navigation transition
//
// Movie/series detail is a NavigationStack push on every platform.
//
// iOS/iPadOS: a fluid zoom — the tapped card artwork expands into the detail layer
// (`.navigationTransition(.zoom)` + `matchedTransitionSource`).
//
// tvOS: no animated transition. SwiftUI won't animate a NavigationStack push/pop on tvOS (it's an
// instant cut) and `.zoom` is a no-op there. A state-driven crossfade *was* tried — it dissolved
// correctly but couldn't hold focus (the detail opens on a loading skeleton with no focusable view,
// so focus went nil: ~80% of the time Menu escaped the whole screen and the detail's buttons were
// dead). The system stack push manages focus and Menu-back for free, so we use it — the instant cut
// matches the rest of tvOS navigation (e.g. the library list → grid push) until Apple gives us an
// animatable stack transition there.

extension EnvironmentValues {
    /// Namespace for `matchedTransitionSource` / `.navigationTransition(.zoom)` in this stack.
    /// iOS/iPadOS-only effect; the key stays cross-platform because `MediaTile` reads it
    /// unconditionally (it's simply never honored on tvOS, where there's no zoom).
    @Entry var itemZoomNamespace: Namespace.ID? = nil

    /// Set on `NavigationLink` labels so `MediaTile` can mark its artwork (not the title row) as
    /// the zoom source. Inert on tvOS — the source modifier ignores it there.
    @Entry var itemZoomNavigationValue: ItemNavigation? = nil
}

extension View {
    /// Registers movie/series detail destinations and wires the transition: a zoom push on
    /// iOS/iPadOS, a plain push on tvOS (see the header).
    func itemDetailNavigation() -> some View {
        modifier(ItemDetailNavigationModifier())
    }

    /// Marks artwork (or a tile) as the zoom source for the given navigation value. iOS-only
    /// effect; inert on tvOS, but called unconditionally by `MediaTile`.
    func itemZoomTransitionSource(_ navigation: ItemNavigation) -> some View {
        modifier(ItemZoomTransitionSourceModifier(navigation: navigation))
    }
}

private struct ItemDetailNavigationModifier: ViewModifier {
    @Namespace private var namespace
    /// Drives the programmatic push from context-menu actions (`\.pushItemDetail`). Distinct from the
    /// `for:`-based destination below, which NavigationLink taps trigger — `item:` is a binding-based
    /// presentation, so the two coexist and both resolve through the same `itemDetailDestination`.
    /// `navigationDestination(item:)` auto-resets it to nil on pop.
    @State private var pendingNav: ItemNavigation?

    func body(content: Content) -> some View {
        content
            .environment(\.itemZoomNamespace, namespace)
            // Inject the programmatic-push action so menu items on tiles anywhere in this stack can
            // request a detail push without owning a NavigationLink.
            .environment(\.pushItemDetail, PushItemDetailAction(stack: namespace) { pendingNav = $0 })
            .navigationDestination(for: ItemNavigation.self) { nav in
                itemDetailDestination(nav)
                    #if !os(tvOS)
                    .navigationTransition(.zoom(sourceID: nav, in: namespace))
                    #endif
            }
            // Menu-initiated push: a plain push (no matchedTransitionSource exists for a menu, and a
            // degraded zoom would just cut). Lives at the stack root beside the `for:` destination,
            // never inside the lazy grids/shelves that host the tiles.
            .navigationDestination(item: $pendingNav) { nav in
                itemDetailDestination(nav)
            }
    }

    @ViewBuilder
    private func itemDetailDestination(_ nav: ItemNavigation) -> some View {
        detailContent(nav)
            .tvHidesTabSidebar()
    }

    @ViewBuilder
    private func detailContent(_ nav: ItemNavigation) -> some View {
        switch nav {
        case .movie(let id, let source):
            switch source {
            case .jellyfin(let session): MovieDetailView(itemID: id, session: session)
            case .fileServer:
                // File-server items are play-only — they never create an ItemNavigation value,
                // so this arm is unreachable.
                EmptyView()
            }
        case .series(let id, let source):
            switch source {
            case .jellyfin(let session): SeriesDetailView(itemID: id, session: session)
            case .fileServer:
                // File-server items are play-only — they never create an ItemNavigation value,
                // so this arm is unreachable.
                EmptyView()
            }
        }
    }
}

private struct ItemZoomTransitionSourceModifier: ViewModifier {
    let navigation: ItemNavigation

    func body(content: Content) -> some View {
        #if os(tvOS)
        // No zoom on tvOS (see header) — marking a source would be inert, so skip it.
        content
        #else
        sourced(content)
        #endif
    }

    #if !os(tvOS)
    @Environment(\.itemZoomNamespace) private var namespace

    @ViewBuilder
    private func sourced(_ content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: navigation, in: namespace) { source in
                source.clipShape(.rect(cornerRadius: Radius.tile))
            }
        } else {
            content
        }
    }
    #endif
}

// MARK: - Item navigator

/// Wraps a tile with the tap behavior `MediaTileTap` resolves for its item kind.
struct ItemNavigator<Label: View>: View {
    /// What tapping a *movie* tile does. Library and Search are browse-first, so they keep the
    /// detail push (the default). Home is play-first — its shelves are Continue Watching / Next
    /// Up — so it plays the movie immediately, resuming from saved progress like an episode.
    enum MovieTap {
        case opensDetail
        case plays
    }

    let item: Item
    let session: Session
    var movieTap: MovieTap = .opensDetail
    @ViewBuilder let label: () -> Label

    @Environment(PlaybackPresenter.self) private var playback

    var body: some View {
        arm
            // The per-arm long-press menu. Attached once here, off the tile's ARM — the menu spec is a
            // function of tap behavior, not the screen. `showsGoToSeries` stays true: ItemNavigator is
            // never a series' own detail page (that shelf attaches A′ itself).
            .mediaTileContextMenu(
                item: item,
                session: session,
                context: MediaTileMenuContext(moviePlaysOnTap: movieTap == .plays)
            )
    }

    @ViewBuilder
    private var arm: some View {
        switch MediaTileTap.resolve(item, on: session, moviePlays: movieTap == .plays) {
        case .play:
            // The player resolves the stream URL and resume position from the item under its loading
            // veil, overlapping detail and PlaybackInfo using the tile's known resume state.
            Button { playback.play(item, in: session) } label: { label() }
                .pressableTileButton()
        case .openDetail(let navigation):
            detailLink(navigation)
        }
    }

    private func detailLink(_ nav: ItemNavigation) -> some View {
        NavigationLink(value: nav) {
            #if os(tvOS)
            label()
            #else
            label().environment(\.itemZoomNavigationValue, nav)
            #endif
        }
        .pressableTileButton()
    }
}
