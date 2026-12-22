import SwiftUI
import CoreMedia
import ParallaxCore
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxFeatures

struct PlayerView: View {
    /// What to play — the root hosts' shared entry point (`PlayerPresentationHost` on iOS, the
    /// tvOS full-screen cover).
    let request: PlaybackPresenter.Request

    @Environment(AppModel.self) private var app
    @Environment(PlaybackPresenter.self) private var playback
    #if !os(tvOS)
    /// The host's presentation state (the surface's travel) the pull gesture
    /// drives — injected by `PlayerPresentationHost`, the only iOS mount point.
    @Environment(PlayerPresentation.self) private var presentation
    #endif
    @State private var viewModel: PlayerViewModel?
    #if os(tvOS)
    /// The HUD (floor → swipeScrub → clickSeek → fullHUD, and what the user is doing inside the
    /// full chrome) and its timers, driven by `TVRemoteInputView`. Built with the player.
    @State private var controls: PlayerRemoteControls?
    /// Before the player exists the surface shows the full chrome, as a fresh HUD does.
    private var hudState: PlayerHUDState { controls?.state ?? .fullHUD }
    #else
    /// The chrome's visibility, what the user is doing inside it, and its timers, owned here so
    /// the status bar, home indicator and pull-to-dismiss derive from the same model the controls
    /// drive. Built with the player.
    @State private var controls: PlayerTouchControls?
    #endif

    /// Chrome visibility. tvOS: the full chrome is mounted (`PlayerHUDState.chromeUp`).
    private var chromeVisible: Bool {
        #if os(tvOS)
        hudState.chromeUp
        #else
        controls?.visible ?? true
        #endif
    }

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            playbackSurface
                #if !os(tvOS)
                // The video, veil and HUD mount when the session resolves, which can be after
                // the present slide has begun. Without the group each leaf animates its own
                // position, and a late leaf has no animation to join: it appears at rest while
                // the floor is still travelling. The floor stays outside the group: a group
                // resolves its children's safe area where it was laid out — parked below the
                // screen, clear of the status bar — and keeps that until something inside
                // re-lays it out, so a floor in here stopped at the status bar's edge through
                // the slide and then snapped up under it.
                .geometryGroup()
                #endif
        }
        // The artwork hue, published ONCE for every scrub surface under the player — the HUD
        // scrubber, the floor bar, the seek-flash bar. It is a property of the session, not of
        // any one bar, so no mount point has to know it exists in order to forward it. White
        // until the poster's accent lands, and white forever if it never does.
        .environment(\.scrubAccent, viewModel?.scrubAccent ?? .white)
        // VoiceOver's two-finger double-tap toggles playback from anywhere on the surface.
        .accessibilityAction(.magicTap) { viewModel?.togglePlayPause() }
        // On the whole stack, floor included: the pull moves ONE layer — the
        // same unit the Close button's dismissal slides — not a card over a
        // parked backdrop (see PlayerPullToDismiss).
        #if !os(tvOS)
        // exclusionsActive: the scrub bar's no-pull zone only counts while the
        // chrome is hit-testable — hidden chrome leaves the whole surface as
        // the sheet handle.
        .playerPullToDismiss(
            presentation: presentation,
            isEnabled: controls?.pullToDismissEnabled ?? true,
            exclusionsActive: chromeVisible
        ) { exitPlayer() }
        #endif
        .animation(.playerCoverFade, value: viewModel?.showsLoadingScrim ?? true)
        .animation(.playerCoverFade, value: viewModel?.trackSwitchScrim != nil)
        // The chip's wiggle is silent and may be off screen; VoiceOver hears it here.
        .task(id: viewModel.map(ObjectIdentifier.init)) {
            guard let viewModel else { return }
            for await words in viewModel.announcements() {
                AccessibilityNotification.Announcement(words).post()
            }
        }
        // The debug panel presents from the HUD's chip row (PlayerControlsView)
        // like the track menus — a corner overlay was unreachable (and its
        // ScrollView unscrollable) by the tvOS focus engine.
        // No blanket .ignoresSafeArea() here: the black floor, video host, and reload
        // cover each opt into full-bleed individually (see above), while the chrome
        // (top bar, scrubber) and status bar respect the safe area. The status bar
        // hides in lockstep with the chrome.
        #if !os(tvOS)
        // PlayerControlsView's HUDInsetLatch reads the same rule: it only adopts the
        // safe-area inset while this bar shows.
        .statusBarHidden(controls?.statusBarHidden ?? false)
        // No `.defersSystemGestures(on: .top)`: deferring the top edge is what made
        // Control Center / Notification Center need TWO swipes (the first only surfaced
        // the system grabber). We'd added it so the pull-to-dismiss owned the top zone,
        // but the pull works from anywhere on the surface — so the cost of dropping it is
        // only that a downward drag begun ON the very top edge goes to the system shade
        // instead of dismissing. Single-swipe access to the system overlays wins.
        #endif
        .persistentSystemOverlays(systemOverlaysVisible ? .automatic : .hidden)
        .animation(.playerStateCrossfade, value: chromeVisible)
        .task { await beginSession() }
        // The controls follow the player for as long as the surface lives; their timers end
        // with it.
        .task(id: controls.map(ObjectIdentifier.init)) { await controls?.run() }
        #if !os(tvOS)
        // The iPhone player follows the device: presenting it widens the mask to
        // portrait+landscape so the physical orientation drives the rotation (no-op on
        // iPad, which plays any way up). The rotate button forces a side on top of that;
        // `PlayerPresentationHost.sync` narrows back to the portrait browse default when
        // the dismissal begins.
        .onAppear { OrientationController.shared.beginPlayerPresentation() }
        #endif
        #if os(tvOS)
        // The system cover reports no end to its present, so the player counts as arrived
        // and covering the screen when it appears.
        .onAppear {
            playback.presentationSettled(for: request.id)
            playback.presentationCoveredScreen(for: request.id)
        }
        .onDisappear { DisplayCriteriaMatcher.clear() }
        // Every exit — Close, Back off the HUD, a finished film — clears the request; hand
        // display-mode selection back to the system as the player leaves.
        .onChange(of: playback.request == nil) { _, closed in
            if closed { DisplayCriteriaMatcher.clear() }
        }
        // A movie / series finale that played to its end closes the player (`runPlayer`);
        // hand display-mode selection back as it goes, like the Close chevron does.
        .onChange(of: viewModel?.playbackDidComplete) { _, done in
            if done == true { DisplayCriteriaMatcher.clear() }
        }
        #endif
        // The player is an immersive "screening room": pin the whole surface (video
        // host, controls, subtitle/loader/error/debug overlays) to dark appearance so
        // every bare `.glassEffect(.regular)` resolves to the same dark frosted
        // material regardless of the app's light/dark setting. Without this, in light
        // mode the large bottom scrubber panel picks up the light glass variant while
        // the small circle buttons barely show it, so they read as different palettes.
        // Outermost so `.overlay(...)` content (loading scrim, debug HUD) inherits it;
        // matches the dark pin already on the track menus (`TrackMenuPanel`).
        .environment(\.colorScheme, .dark)
    }

    /// Builds the player's view model on first appearance and runs its session for as long as
    /// the view's `.task` lives. One-shot (guarded on `viewModel == nil`): the `.task` can
    /// re-fire, but the session is built once.
    private func beginSession() async {
        guard viewModel == nil else { return }
        await app.runPlayer(for: request) { vm in
            viewModel = vm
            #if os(tvOS)
            controls = app.makeRemoteControls(for: vm, landing: .seconds(ScrubTravel.landingSeconds))
            #else
            controls = app.makeTouchControls(for: vm)
            #endif
            #if DEBUG
            // Playback Lab seam: hand the live view model to a scripted lab run (no-op when no
            // lab is active). Before start(), so the lab observes the loading phase from its
            // first beat.
            if case .file = request.target { PlaybackLabRunner.active?.attach(vm) }
            #endif
        }
    }

    /// Everything above the player's black floor — video host, veils, HUD, and
    /// overlays — as ONE concrete view, so the iOS pull-to-dismiss can move it
    /// as a single card (offset/scale/clip apply once, not per ZStack child).
    @ViewBuilder
    private var playbackSurface: some View {
        ZStack {
            if let vm = viewModel {
                // Mounted once, with stable identity across .loading→.playing, so the layer is
                // attached before the first frame. Isolated so HUD/scrub updates in `PlayerView`
                // don't re-evaluate `AVKitVideoLayerHost`.
                PlayerVideoLayer(vm: vm)
                // Under the chrome, over the video: visual only (hit testing off),
                // so loading never blocks the HUD mounted below.
                if vm.showsLoadingScrim {
                    loadingVeil
                }
                switch vm.phase {
                case .idle, .loading, .playing:
                    if vm.showsPlaybackOverlays {
                        SubtitleOverlayView(vm: vm)
                    }
                    #if os(tvOS)
                    // Isolated subview so scrub/floor HUD transitions (`dimsVideo`,
                    // `showsFloorScrubBar`, `showsPausedOverlay`, `SeekFlight`) don't re-evaluate
                    // `PlayerView.body` or sibling video/subtitle layers.
                    if let controls {
                        TVPlaybackOverlay(vm: vm, session: request.session, controls: controls)
                    }
                    #else
                    // One identity from loading through playing (the video host's
                    // lesson above): the HUD is live the moment the player appears —
                    // tap-to-toggle, Close in its real spot, and the track chips as
                    // soon as their lists populate. Engine-backed transport is gated
                    // inside on vm.phase, so nothing inert looks tappable.
                    if let controls {
                        PlayerControlsView(vm: vm, session: request.session, controls: controls,
                                           pullDragging: presentation.isDragging) { exitPlayer() }
                    }
                    #endif
                    // Contextual Skip Intro/Recap · Next Episode button — a sibling
                    // layer ABOVE the chrome so it's independent of the auto-hide HUD
                    // (it shows over a clean frame on segment entry). iOS taps it
                    // directly; tvOS drives it through the remote controls' `send`.
                    if vm.showsPlaybackOverlays {
                        PlayerSegmentPrompt(vm: vm, enabled: controls?.segmentPromptEnabled ?? false)
                    }
                    // A failed audio switch that fell back to the previous track:
                    // playback continues underneath; the scrim offers retry / keep.
                    if let scrim = vm.trackSwitchScrim {
                        trackSwitchFailureOverlay(scrim, vm: vm)
                            .transition(.opacity)
                    }
                case .failed:
                    if let scrim = vm.stoppedScrim {
                        errorOverlay(scrim, vm: vm)
                    }
                }
            } else {
                // Pre-VM beat (dependency factories resolving) — veil only.
                loadingVeil
            }
        }
    }

    /// System overlays (home indicator) follow the chrome — and on iOS also hide
    /// during a drag-scrub, whose collapsed HUD reads as a clean screen.
    private var systemOverlaysVisible: Bool {
        #if os(tvOS)
        chromeVisible
        #else
        controls?.systemOverlaysVisible ?? true
        #endif
    }

    /// Exit on user intent. Through the presenter, not `\.dismiss`: on iOS the player is a
    /// root overlay (no presentation to dismiss); on tvOS clearing the request drives the
    /// cover's item binding to nil all the same. The presenter's exit hand-off ends audio now
    /// and tears down after the slide-out (`PlayerViewModel.beginExit`).
    private func exitPlayer() {
        playback.dismiss()
    }

    /// Loading visual: a calm monochrome scrim over the video surface — a dim wash
    /// with the white indeterminate ring — NOT a frosted blocking pill: hit testing
    /// is off, so the HUD layered above stays fully interactive while the stream
    /// resolves/buffers. On a transcode track switch the engine is paused + reused,
    /// so the last frame stays under the lighter audio-switch dim until the new
    /// stream plays; on a first play the field is the black floor.
    private var loadingVeil: some View {
        GeometryReader { geo in
            PlayerLoadingScrim(
                mode: scrimFlavor,
                label: viewModel?.loaderTitle ?? PlayerViewModel.LoaderCaption.loadingVideo,
                sublabel: viewModel?.loaderSubtitle,
                accessibilityLabel: viewModel?.loaderAccessibilityLabel ?? PlayerViewModel.LoaderCaption.loadingVideo,
                metrics: .forSurface(geo.size)
            )
        }
        // Full-bleed like the video host: the chrome toggles the status bar and
        // home indicator, and a safe-area-bounded veil would shift its centred
        // ring a few points every time the HUD shows/hides.
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private var scrimFlavor: PlayerLoadingScrim.Mode {
        guard let vm = viewModel else { return .coldStart }
        return vm.isMidSessionReload || vm.showsStallScrim ? .liveFrame : .coldStart
    }

    /// Isolated video host layer so `PlayerView` chrome/overlay updates don't re-evaluate
    /// `AVKitVideoLayerHost` on unrelated HUD transitions.
    private struct PlayerVideoLayer: View {
        let vm: PlayerViewModel
        @Environment(PlaybackPresenter.self) private var playback

        var body: some View {
            if vm.showsVideo, let engine = vm.engine {
                AVKitVideoLayerHost(
                    engine: engine,
                    canAttachPiP: playback.isPresentationFullyCovered,
                    onPiPReady: { start in
                        vm.startPiPAction = start
                    },
                    onFreezeReady: { freeze, unfreeze in
                        vm.freezeSurfaceAction = freeze
                        vm.unfreezeSurfaceAction = unfreeze
                    }
                )
                .ignoresSafeArea()
                .opacity(vm.showsPicture ? 1 : 0)
                .animation(.playerCoverFade, value: vm.showsPicture)
            }
        }
    }

    /// Fatal failure: the general playback error scrim ("Playback Stopped"), with
    /// the raw diagnostics in a monospace support block. White-on-dark over the
    /// black player surface.
    @ViewBuilder
    private func errorOverlay(_ scrim: PlayerFailureScrim, vm: PlayerViewModel) -> some View {
        GeometryReader { geo in
            let metrics = PlayerMetrics.forSurface(geo.size)
            PlayerErrorScrim(
                title: scrim.title,
                message: scrim.message,
                details: scrim.details,
                announcement: scrim.announcement,
                metrics: metrics
            ) {
                if let retry = scrim.retry {
                    PlayerGlassChip(systemImage: "arrow.clockwise", label: retry, isActive: true,
                                    metrics: metrics, accessibilityLabel: retry) {
                        Task { await vm.retry() }
                    }
                }
                #if !os(tvOS)
                // tvOS has no pasteboard; elsewhere the raw block is one tap from a
                // bug report.
                if let copyDetails = scrim.copyDetails {
                    PlayerGlassChip(systemImage: nil, label: copyDetails, metrics: metrics,
                                    accessibilityLabel: copyDetails) {
                        UIPasteboard.general.string = scrim.details
                    }
                }
                #endif
                PlayerGlassChip(systemImage: nil, label: scrim.dismiss, metrics: metrics,
                                accessibilityLabel: scrim.dismiss) { exitPlayer() }
            }
        }
        #if os(tvOS)
        // Back mirrors the Close pill. Focus sits on the buttons, so this rides the
        // focused responder chain (a sibling input adapter would never see Menu).
        .onExitCommand { exitPlayer() }
        #endif
    }

    /// Non-fatal failure: an audio- or (PGS burn-in) subtitle-track switch died but
    /// playback already fell back to the previous track (the design's silent
    /// fallback) — this scrim is the loud part, offering a retry. Mounted ABOVE the
    /// chrome so its buttons are tappable, but its dim passes touches through, so
    /// the scrubber and menus stay live.
    @ViewBuilder
    private func trackSwitchFailureOverlay(
        _ scrim: PlayerFailureScrim, vm: PlayerViewModel
    ) -> some View {
        GeometryReader { geo in
            let metrics = PlayerMetrics.forSurface(geo.size)
            PlayerErrorScrim(
                title: scrim.title,
                message: scrim.message,
                announcement: scrim.announcement,
                metrics: metrics
            ) {
                if let retry = scrim.retry {
                    PlayerGlassChip(systemImage: "arrow.clockwise", label: retry, isActive: true,
                                    metrics: metrics, accessibilityLabel: retry) {
                        Task { await vm.retryFailedTrackSwitch() }
                    }
                }
                PlayerGlassChip(systemImage: nil, label: scrim.dismiss, metrics: metrics,
                                accessibilityLabel: scrim.dismiss) { vm.dismissTrackSwitchFailure() }
            }
        }
        #if os(tvOS)
        // Back = "Keep Current Track" — dismiss without killing playback.
        .onExitCommand { vm.dismissTrackSwitchFailure() }
        #endif
    }

    #if os(tvOS)
    /// Isolated tvOS floor / swipe-scrub / full-HUD overlay. Kept as its own `View` so scrub and
    /// floor transitions (`dimsVideo`, `showsFloorScrubBar`, `SeekFlight`) don't invalidate
    /// `PlayerView.body`.
    private struct TVPlaybackOverlay: View {
        let vm: PlayerViewModel
        let session: Session?
        let controls: PlayerRemoteControls

        var body: some View {
            // One evaluation: the mount decision below and the fade's key are the same question.
            let showsScrubBar = controls.showsFloorScrubBar
            let hudState = controls.state
            ZStack {
                // Analog pans are captured at the window level in EVERY state (one
                // recognizer for the surface's lifetime, so an in-flight pan keeps
                // streaming deltas across floor↔scrub↔fullHUD transitions). The controls
                // gate what reaches the HUD per state, and every observed pan/press feeds the
                // inactivity timer — including the focus-engine interactions in `.fullHUD`
                // that never reach `send` — so the full HUD can auto-hide without hiding
                // mid-interaction.
                TVPanCatcher(progressPerPoint: 0.00005,
                             onActivity: { controls.noteActivity() }) { controls.pan($0) }
                    .allowsHitTesting(false)

                // The raw adapter owns the remote's PRESSES on the floor and during a floor
                // scrub. It's unmounted whenever the chrome is up — `.fullHUD` and a scrub that
                // began on its scrubber — so the focus engine drives the chips/scrubber, and
                // while the switch-failure scrim shows, so its buttons can take focus (a mounted
                // adapter would swallow Select/Menu).
                if controls.takesRemotePresses {
                    TVRemoteInputView(onEvent: { controls.send($0) })
                        .ignoresSafeArea()
                }

                // Dim the video while scrubbing so the lone progress bar reads clearly (the
                // design's brightness drop; saturation isn't feasible on a hardware layer).
                // Animated by the parent ZStack's `.animation(.playerStateCrossfade, value: controls.dimsVideo)`.
                Color.playerVideoDim.opacity(controls.dimsVideo ? 1 : 0)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                // Paused status — dim + flat center glyph. Mounted for the whole eligible
                // window (`showsPausedOverlay`) and fed the live pause intent; the overlay owns
                // its glyph lifecycle (pause in → hold → play morph → close) so a resume gets a
                // play-glyph beat instead of a hard cut. On the floor it brings its own dim.
                if controls.showsPausedOverlay {
                    PlayerPausedOverlay(metrics: .tv, dimmed: !hudState.chromeUp, isPaused: !vm.desiredPlaying)
                        .transition(.opacity)
                }

                // One view identity across every state that shows the bar: swipeScrub↔clickSeek↔the
                // landing floor↔the HUD must NOT cross-fade separate bars — the one bar reads its two
                // indicators off the model, so the hand-offs are position changes, not remounts. Back
                // handling lives INSIDE the controls (one root handler that closes an open panel
                // before folding).
                if hudState.chromeUp || showsScrubBar {
                    PlayerControlsView(vm: vm, session: session, controls: controls,
                                       positionAnimation: scrubPositionAnimation)
                        .transition(.opacity)
                }
            }
            // Key the cross-fades on what actually changes on screen, not on `hudState`: these
            // flags cover every kind change (a scrub flips the dim, floor↔HUD flips
            // `hudState.chromeUp`), and every scrub shares one bar identity above, so it needs no
            // transition at all.
            .animation(.playerStateCrossfade, value: controls.dimsVideo)
            // The lone bar outlives the dim — it stays for the landing on the floor — so its own fade
            // needs its own key.
            .animation(.playerStateCrossfade, value: showsScrubBar)
            // Fast ease-out so a Menu press mid-reveal feels instant — the chrome is
            // opacity-driven and the animation retargets from its current value.
            .animation(.chromeToggle, value: hudState.chromeUp)
            .animation(.playerStateCrossfade, value: vm.desiredPlaying)
            // …and the stall scrim's arrival, so a paused→stall flip fades the paused
            // glyph out instead of popping it (review-found).
            .animation(.playerStateCrossfade, value: vm.showsStallScrim)
            // Dedicated Play/Pause button → the HUD, in every state.
            .onPlayPauseCommand { controls.send(.playPause) }
        }

        /// The position animation every tvOS bar rides: 1:1 under an analog swipe (the displayed
        /// head must equal what the commit lands on), a spring for a discrete step and the landing.
        private var scrubPositionAnimation: Animation? {
            controls.animatesDiscreteStep ? PlayerProgressBar.stepSpring : nil
        }
    }
    #endif
}
