import SwiftUI
import ParallaxFeatures
import ParallaxJellyfin

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(AppRouter.self) private var router
    @Environment(PlaybackPresenter.self) private var playback

    var body: some View {
        @Bindable var router = router
        #if os(tvOS)
        // Eager body-scope read: Observation only tracks properties read DURING
        // body evaluation, and the tvOS cover's `Binding(get:)` closure runs
        // outside it — without this line the tvOS player would never present or
        // dismiss. (iOS reads playback state only via `isPlayerPresent` in the
        // `.disabled` gate below, so RootView re-evaluates twice per playback
        // session — present and teardown — which is cheap: nothing under it churns.)
        let playerRequest = playback.request
        #endif
        // The launch animation plays over the real root from process start; the
        // content beneath it boots (and fetches) as normal during the hold.
        LaunchRevealHost {
            Group {
                switch router.destination {
                case .bootstrapping, .home:
                    // One `RootTabView` for bootstrap + home so finishing `ServerStore.load()`
                    // doesn't tear down tabs mid-flight (that cancelled Home's first request).
                    //
                    // The single screen floor lives HERE, behind the whole tab host — not sprayed
                    // per-screen inside each NavigationStack. It sits under the sidebar/tab-bar glass
                    // too, so the chrome reads as a solid tinted bar (there's nothing but a flat color
                    // to refract anyway). Content stacks on top of this one constant floor, which is
                    // what lets the tvOS detail crossfade dissolve over a background that never moves.
                    Group {
                        #if os(tvOS)
                        FocusRootView()
                        #else
                        // While the player overlay owns the screen, disable the tab host
                        // beneath it: the iPad `.sidebarAdaptable` TabView (a UISplitViewController)
                        // keeps its sidebar gesture live on an ancestor of the overlay, so it was
                        // stealing taps in the left ~sidebar-width band — the double-tap-seek
                        // "left half dead" bug. Nothing under the player should be interactive anyway.
                        // `isPlayerPresent` (not `request`) so the gate holds through the slide-out
                        // teardown, when the player still covers the screen but `request` is already nil.
                        RootTabView()
                            .disabled(playback.isPlayerPresent)
                            .modifier(HideWhenPlayerCoversScreen())
                        #endif
                    }
                    .background(BackgroundField.style.ignoresSafeArea())
                case .login:
                    // Login sits outside `RootTabView`, so it carries its own floor. The source
                    // picker (Jellyfin / SMB) fronts the sign-in form; `LoggedOutRootView` owns
                    // the sheet vs. full-screen presentation per platform.
                    LoggedOutRootView()
                }
            }
        }
        // Monochrome chrome: no brand accent anywhere. This overrides the system
        // accent for every control (selection, toggles, links) beneath the root.
        // Not on tvOS: there an explicit tint turns every `.glass` button's focused platter into a
        // tint-colored fill under a white label (white-on-white in dark mode), and the
        // monochrome AccentColor asset already keeps the accent off blue.
        #if !os(tvOS)
        .tint(Color.label)
        #endif
        // iPad's settings sheet lives at the stable root — ABOVE RootTabView's
        // `.id(activeServerID)` remount — so switching/adding a server from inside it (which
        // re-points the router) doesn't tear the open panel down. iPhone uses a Settings tab
        // instead (see RootTabView), so this only ever fires on iPad's sidebar-footer action.
        #if !os(tvOS)
        .sheet(isPresented: $router.presentingSettings) {
            SettingsView(app: app, isModal: true)
        }
        #endif
        // The player lives at the stable root — ABOVE RootTabView's
        // `.id(activeServerID)` remount — so a server switch can't force-dismiss it
        // and then re-present the previous server's player from a stale request.
        //
        // iOS: an overlay LAYER, not a `fullScreenCover` — a cover's container is
        // opaque, so the pull-to-dismiss could only ever reveal black above the
        // pulled surface. As a real layer over the live UI, the pull (and the
        // slide-out it hands off to) genuinely uncovers the screen that started
        // playback, like dragging a sheet. tvOS keeps the cover: no pull gesture
        // there, and the cover's focus containment is load-bearing.
        #if os(tvOS)
        .fullScreenCover(item: Binding(
            get: { playerRequest },
            set: { if $0 == nil { playback.dismiss() } }
        )) { request in
            PlayerView(request: request)
        }
        #else
        // Explicit offset-driven layer, NOT `if let` + `.transition` — a
        // transition's placement spring proved clobberable by the player's own
        // mid-flight commits (stuck half-presented, dropped slide-up, cut
        // slide-out). See `PlayerPresentationHost` for the full story.
        .overlay {
            PlayerPresentationHost()
        }
        #endif
        // Outermost so the settings sheet and the player layer inherit it too.
        .bridgesReducedResourceUsage()
        // iOS 27 made the automatic top edge a hard blur with a border under it. The app's
        // bars are floating glass buttons over artwork, which the soft edge is for.
        #if !os(tvOS)
        .scrollEdgeEffectStyle(.soft, for: .top)
        #endif
    }
}

#if !os(tvOS)
/// Hides the underlying tab host while the opaque player overlay covers the entire screen,
/// preventing `statusBarHidden` toggles from forcing Core Animation to re-composite both the
/// tab/navigation glass stack and the player chrome in the same frame (which produced 74–75
/// offscreen render passes on iPad). Restores opacity synchronously when a pull-to-dismiss drag
/// or dismissal begins (`isPlayerCoveringScreen` drops immediately).
private struct HideWhenPlayerCoversScreen: ViewModifier {
    @Environment(PlaybackPresenter.self) private var playback

    func body(content: Content) -> some View {
        content.opacity(playback.isPlayerCoveringScreen ? 0 : 1)
    }
}
#endif
