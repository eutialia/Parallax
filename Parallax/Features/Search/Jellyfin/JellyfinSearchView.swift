import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// Builds the search model once, on the first appearance, and keeps the provider list current.
struct JellyfinSearchView: View {
    let app: AppModel
    @State private var viewModel: JellyfinSearchViewModel?

    var body: some View {
        Group {
            if let viewModel {
                JellyfinSearchScreen(viewModel: viewModel)
            } else {
                Color.clear.screenFloor()
            }
        }
        .task {
            let model = viewModel ?? JellyfinSearchViewModel(app: app)
            viewModel = model
            await model.run()
        }
    }
}

private struct JellyfinSearchScreen: View {
    /// Owns the query, the scope and the provider list; the `.searchable` modifier lives here
    /// while `JellyfinSearchContent` and `SearchRefiningOverlay` hold the changing state reads.
    @Bindable var viewModel: JellyfinSearchViewModel

    var body: some View {
        JellyfinSearchContent(viewModel: viewModel)
        // The SYSTEM search FIELD on every platform — no custom in-content field. tvOS renders
        // the HIG search screen (system keyboard on top, results beneath). iPhone/iPad use the
        // DRAWER placement: the wide bar stacked below the nav bar, shown ONLY on this tab —
        // the Apple-TV-app search layout the WWDC25-323 session also demonstrates (~13:24),
        // NOT the default iPadOS 26 trailing-corner field. Being chrome-hosted keeps the field
        // out of the keyboard-avoidance path that shoved the old in-content bar off-screen.
        //
        // TRIED AND REVERTED (2026-08-10, owner-rejected on device): `.searchable` hoisted onto
        // the TabView paired with the tab's `role: .search` — the session's OTHER search shape.
        // That floats a search affordance across every tab's chrome; this app wants the field to
        // exist only on the search page, full width. Don't re-hoist.
        //
        // The scope selector is OURS on BOTH platforms — deliberately no `.searchScopes` in any
        // production path. (The one exception is `SearchScopeBandPreview`, a `#if !os(tvOS) && DEBUG`
        // A/B harness that renders the system control on purpose, to keep the comparison this
        // decision rests on reproducible.)
        // tvOS used to use it and the bar rendered in the search PRESENTATION layer: chrome outside
        // this view tree, so it could never scroll away with the results (it read as "always
        // centered" on device) and the focus engine treated it as system chrome. tvOS now draws
        // `SearchScopeChips` inside the scrolling content; iOS keeps the segmented Picker above it.
        #if os(tvOS)
        .searchable(text: $viewModel.query, prompt: JellyfinSearchViewModel.fieldPrompt)
        #else
        .searchable(
            text: $viewModel.query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: JellyfinSearchViewModel.fieldPrompt
        )
        // Keep the stacked drawer field IN PLACE while editing. Without this, activating
        // search lets the toolbar "adapt to the search presentation" — on iPadOS 26 the
        // wide drawer bar collapses into the top-trailing corner the moment it's tapped.
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        #endif
        // Media titles are proper nouns and non-dictionary words ("Nosferatu", "Ex
        // Machina") — the old custom field disabled these deliberately; carry that
        // through to the system field (both propagate via the environment).
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        // Match the old custom-bar behavior: the first scroll motion drops the keyboard
        // (the system default keeps it up for plain ScrollViews). No-op on tvOS.
        .scrollDismissesKeyboard(.immediately)
        #if os(tvOS)
        // Drop the system search screen below the floating sidebar pill — see
        // `AppLayout.tvSearchTopClearance`. Applied INSIDE the stack (on the searchable
        // screen, not the NavigationStack) so pushed detail heroes stay full-bleed.
        .padding(.top, AppLayout.tvSearchTopClearance)
        #else
        // Keep a (title-less) nav bar so the .zoom push into item detail still has a
        // shared bar to hand its back button to — never `.toolbar(.hidden)` here.
        .navigationBarTitleDisplayMode(.inline)
        // Transparent bar, matching Home and the detail screens: the drawer + scope strip
        // otherwise paint the system bar material — an off-tone band that doesn't blend
        // with the daylight floor. Background only; the bar itself stays (zoom rule above).
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        #endif
        .screenFloor()
        .itemDetailNavigation()
        // Search's status states (idle prompt, no results, failed) always render under the
        // system search keyboard — focus always has a real home here, so the tvOS
        // focus-target fallback must not add an invisible surface that competes with it
        // (see `statusStateProvidesTVFocusTarget`).
        .environment(\.statusStateProvidesTVFocusTarget, false)
    }
}

/// Content beneath the `.searchable` shell: excludes `viewModel.showsRefiningIndicator`
/// (isolated in `SearchRefiningOverlay`) so toggling the refining pill never re-evaluates the
/// scroll shell or results grid.
private struct JellyfinSearchContent: View {
    let viewModel: JellyfinSearchViewModel
    @Environment(\.appIdiom) private var idiom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            #if !os(tvOS)
            IOSSearchScopeBar(viewModel: viewModel)
            #endif

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // iOS only: coordinates the scope row's slide with the content swap it rides on.
        // tvOS draws its own scope row (`SearchScopeChips`) in-content now, inside the
        // persistent `TVSearchScopeSurface` (see `content` below) — not the system search
        // chrome — but that row doesn't slide in/out with a transition, so it has nothing
        // for this transaction to coordinate.
        #if !os(tvOS)
        .animation(reduceMotion ? nil : .stateCrossfade, value: viewModel.hasActiveSearch)
        #endif
    }

    /// The screen's content, in ONE of two shells.
    ///
    /// tvOS mounts a SINGLE `TVSearchScopeSurface` for every state — including the pre-view-model
    /// placeholder — so the scope-chip row lives at one fixed position in the view tree while the
    /// body under it swaps. That is load-bearing, not tidiness: the row used to be rebuilt inside
    /// each branch, so narrowing the scope to zero results tore the FOCUSED chip out of the tree
    /// and the focus engine handed focus back to the system keyboard.
    ///
    /// iPhone/iPad keep the shape they always had: a scroll shell for the states that scroll, and
    /// the status states BARE — `StatusStateView` sizes itself to the whole viewport, so putting it
    /// inside a scroll view alongside other content is exactly what it's built not to do.
    @ViewBuilder
    private var content: some View {
        if idiom == .tv {
            TVSearchScopeSurface(
                scope: viewModel.scope,
                showsScopes: viewModel.hasActiveSearch,
                isShowingSkeleton: isShowingSkeleton,
                onSelectScope: { viewModel.scope = $0 }
            ) {
                stateBody
            }
            .overlay(alignment: .top) { SearchRefiningOverlay(viewModel: viewModel) }
        } else if scrollsStateBody {
            ScrollView {
                stateBody
            }
            // Only the skeleton locks scrolling; a loaded grid scrolls normally.
            .scrollDisabled(isShowingSkeleton)
            .contentMargins(.horizontal, AppLayout.contentHMargin(idiom: idiom), for: .scrollContent)
            .contentMargins(.vertical, AppLayout.searchContentVMargin(idiom: idiom), for: .scrollContent)
            .overlay(alignment: .top) { SearchRefiningOverlay(viewModel: viewModel) }
        } else {
            stateBody
        }
    }

    /// What the current state draws, with no shell around it — shared by both branches above so the
    /// state vocabulary exists once.
    @ViewBuilder
    private var stateBody: some View {
        switch viewModel.screen {
        case .prompt(let title, let message):
            // No scope row here: `hasActiveSearch` is false at idle, so iOS hides its Picker too.
            StatusStateView(title: title, systemImage: "magnifyingglass", message: message)
        case .loading:
            PosterGridLoadingSkeleton(columns: posterCols, rows: StubCount.searchRows)
        case .noResults:
            StatusStateView.searchNoResults
        case .results(let results):
            // `.equatable()` so scope/shell updates can't re-render unchanged tiles
            // (see JellyfinSearchResultsView).
            JellyfinSearchResultsView(results: results).equatable()
        case .failed(let title, let message):
            StatusStateView.failure(title, message: message)
        }
    }

    /// The states that render scrolling content on iPhone/iPad: the skeleton and a non-empty grid.
    /// The status states own the whole viewport and stay out of a scroll (see `content`).
    private var scrollsStateBody: Bool {
        switch viewModel.screen {
        case .loading, .results: return true
        case .prompt, .noResults, .failed: return false
        }
    }

    /// True while the skeleton is what's on screen; it locks scrolling.
    private var isShowingSkeleton: Bool {
        viewModel.state == .loading
    }

    private var posterCols: Int { AppLayout.searchPosterColumns(idiom: idiom) }
}

#if !os(tvOS)
/// iOS/iPadOS scope row: OURS, in content — deliberately NOT `.searchScopes`.
/// The system scope capsule renders in the search presentation layer with its
/// own Liquid Glass drop shadow and no styling API — an unblended floating
/// slab on the flat floor (render-proven in SearchScopeBandPreview).
///
/// Keyed on the VM's STATE (`hasActiveSearch`), not `query.isEmpty`: the query flips on the
/// keystroke but the content swaps 350ms later (debounce), so a query-keyed
/// row moved in its own separate step — content pushed down first when typing,
/// row hiding first when clearing. State-keyed, the row enters exactly when
/// the placeholder gives way to the skeleton/results (and stays up through
/// the failure state, where switching scope re-runs the search) and leaves
/// exactly when the placeholder returns: one coordinated, symmetric motion.
private struct IOSSearchScopeBar: View {
    @Bindable var viewModel: JellyfinSearchViewModel
    @Environment(\.appIdiom) private var idiom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if viewModel.hasActiveSearch {
            Picker(SearchScopeOption.groupLabel, selection: $viewModel.scope) {
                ForEach(SearchScopeOption.all) { option in
                    Text(option.title).tag(option.scope)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, AppLayout.contentHMargin(idiom: idiom))
            .padding(.top, Space.s8)
            .padding(.bottom, Space.s12)
            // Reduce Motion drops the slide for a plain fade (movement → cross-dissolve).
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
        }
    }
}
#endif

/// Floating indicator while refining an on-screen result set — an overlay on the scroll shell
/// (not an inline row) so the results don't shift down/up on every debounced keystroke. Only
/// over a NON-EMPTY loaded grid: the loading skeleton is already its own progress signal.
/// Isolated so `showsRefiningIndicator` flips never invalidate the search scroll surface or
/// results grid underneath.
private struct SearchRefiningOverlay: View {
    let viewModel: JellyfinSearchViewModel

    var body: some View {
        if viewModel.showsRefiningIndicator {
            SearchRefiningSkeleton()
                // Passive status capsule, not a control — on tvOS it overlays the chip row
                // region, and without this it would swallow focus/select from underneath.
                .allowsHitTesting(false)
        }
    }
}

