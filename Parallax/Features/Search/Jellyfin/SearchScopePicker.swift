import SwiftUI
import ParallaxCore
import ParallaxFeatures

/// All, or only movies, shows or episodes.
///
/// Not `.searchScopes`: the system draws that bar outside the page, so on Apple TV it stays put
/// while the results scroll under it.
struct SearchScopePicker: View {
    @Binding var scope: SearchScope

    var body: some View {
        Picker(SearchScopeOption.groupLabel, selection: $scope) {
            ForEach(SearchScopeOption.all) { option in
                Text(option.title).tag(option.scope)
            }
        }
        .pickerStyle(.segmented)
    }
}

/// The tvOS search screen's ONE scroll surface: the persistent scope picker above whatever the
/// current state renders beneath it.
///
/// Single instance by design. The picker used to be rebuilt inside each state branch — inside the
/// results grid's own ScrollView when loaded, inside a plain VStack when empty or failed, inside the
/// skeleton's ScrollView while loading — so narrowing the scope to zero results tore the FOCUSED
/// picker out of the tree and the focus engine handed focus back to the system keyboard, stranding
/// the user in the exact state they needed the picker to escape. One surface at one position in the
/// view tree means the picker keeps its identity (and its focus) while the content under it swaps.
///
/// It also owns the `contentMargins` for every state, so the skeleton→results swap can't shift: one
/// inset, applied once, instead of three hand-synced copies (`AppLayout.searchContentVMargin`).
///
/// tvOS-shaped, so the call site gates it on `idiom == .tv`: iPhone/iPad put their scope Picker in
/// the screen's chrome and must keep their status states OUT of a scroll view (see
/// `StatusStateView`, which sizes itself to the whole viewport).
struct TVSearchScopeSurface<Content: View>: View {
    @Binding var scope: SearchScope
    /// Hidden at idle only — matching iOS, whose Picker rides the same `hasActiveSearch` gate.
    let showsScopes: Bool
    /// Mirrors the iOS shell's `.scrollDisabled(isShowingSkeleton)` (`JellyfinSearchView.content`):
    /// only the skeleton locks scrolling, a loaded grid scrolls normally.
    let isShowingSkeleton: Bool
    @ViewBuilder let content: Content

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if showsScopes {
                    SearchScopePicker(scope: $scope)
                        .padding(.top, AppLayout.chipRowTopPadding)
                        .padding(.bottom, AppLayout.chipRowBottomClearance)
                        .tvFocusSection()
                }
                content
            }
        }
        .scrollDisabled(isShowingSkeleton)
        // Overscan room INSIDE the clip so the picker's or a tile's lift at the leading edge, the
        // top, or the bottom has room to grow — the title-safe-margin approach `LibraryGridView`
        // uses. Deliberately NOT `scrollClipDisabled()`: that fixed the sliced leading-edge shadow
        // by unclipping all four edges, which let scrolled rows paint up over the search chrome. If
        // a shadow still slices on device the remedy is a wider margin, never unclipping.
        .contentMargins(.horizontal, AppLayout.contentHMargin(idiom: idiom), for: .scrollContent)
        .contentMargins(.vertical, AppLayout.searchContentVMargin(idiom: idiom), for: .scrollContent)
    }
}

#if DEBUG
/// tv-idiom regression for the NO-RESULTS state under the persistent picker. `StatusStateView`
/// sizes itself to the whole viewport (`containerRelativeFrame(.vertical)` + `ignoresSafeArea`),
/// and here it is a SIBLING below the picker inside one scroll — this render is what proves
/// the block still reads as centered rather than shoved off the bottom. It is also the state the
/// whole surface exists for: a scope narrowed to nothing, with the picker still there to widen it.
#Preview("TV search — no results", traits: .fixedLayout(width: 1920, height: 1080)) {
    @Previewable @State var scope: SearchScope = .episodes
    TVSearchScopeSurface(scope: $scope, showsScopes: true, isShowingSkeleton: false) {
        StatusStateView.searchNoResults
    }
    .background(Color.background)
    .environment(\.appIdiom, .tv)
    .environment(\.colorScheme, .dark)
    .tint(Color.label)
}

/// Same shape for the FAILURE state — the other branch that used to lose its picker, and the one
/// where switching scope re-runs the search. Its message wraps, so it also checks the taller block
/// against the picker above it.
#Preview("TV search — failed", traits: .fixedLayout(width: 1920, height: 1080)) {
    @Previewable @State var scope: SearchScope = .all
    TVSearchScopeSurface(scope: $scope, showsScopes: true, isShowingSkeleton: false) {
        StatusStateView.failure(
            "Couldn’t Search Your Library",
            message: "Parallax couldn’t reach your servers."
        )
    }
    .background(Color.background)
    .environment(\.appIdiom, .tv)
    .environment(\.colorScheme, .dark)
    .tint(Color.label)
}
#endif
