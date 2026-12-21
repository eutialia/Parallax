import SwiftUI
import AVKit
import CoreMedia
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxFeatures

/// Engine-agnostic player chrome, overlaid on the video host as independent
/// edge-anchored overlays (top bar · centre transport · progress · control row) — no
/// wrapping glass panel; legibility comes from the scrim. Reads `PlayerViewModel` state
/// and drives transport, scrubbing, track selection, and speed.
///
/// The chrome is always white-on-dark (an immersive "screening room" over video). It
/// uses explicit `.white` and bare Liquid Glass rather than the light/dark tokens, and
/// `PlayerView` pins the whole surface to `.dark` so the glass resolves consistently.
///
/// Big screens (tvOS + iPad) scale every size from `PlayerMetrics(width:)`; iPhone uses
/// the fixed `.phone` set with the `phone*` round-button statics. tvOS has no centre
/// transport: the remote plays and pauses, and previous and next sit at the leading end of
/// the chip row. It has no AirPlay/PiP pill either. Touch chrome follows the TV app's player: Close top-left (the
/// Music-style collapse corner), the AirPlay/PiP pill top-right, chips + scrubber
/// alone at the bottom. (The HIG's "AirPlay lower-right" line lost to Apple's own TV
/// app, which clusters these accessories at the top — and the bottom row needed the
/// room once the controls grew to TV-app scale.) The chips sit above the bar at its
/// trailing end and open their menus in place; the times sit under it. tvOS has no
/// Close: the remote's Back closes.
///
/// Controls auto-hide after 3s of inactivity on iOS (suspended while a menu is open
/// or playback is paused); tap anywhere to toggle — instantly, every tap. Double-tap the
/// outer thirds to skip ±10s: the `PlayerSeekFlash` dome is the affordance and the bar
/// rides its bottom alone, and the pair's second tap HIDES the chrome so the HUD never
/// conflicts with them — see `PlayerTouchChrome.tap`. tvOS visibility is
/// `PlayerRemoteControls`': this view is mounted while the HUD is up or the floor's lone bar
/// shows, and only the bar shows for the latter.
///
/// One bar serves every scrub: a finger, a double-tap, a swipe or a click step. While one
/// runs, the bar is the only thing that shows or takes input; everything else fades as one
/// group and stays mounted, so the tvOS focus engine keeps its map.
///
/// On iOS the chrome is mounted from `.loading` onward — the player is operable while
/// the stream resolves/buffers (Close, tap-to-toggle, track chips as their lists
/// populate). Engine-backed transport waits for the player to accept commands.
struct PlayerControlsView: View {
    @Bindable var vm: PlayerViewModel
    /// The Jellyfin session the Episodes shelf's pictures load from; nil for a share film.
    let session: Session?
    #if os(tvOS)
    /// The HUD, its panels and its idle timer, owned by `PlayerView`. The focused scrubber's
    /// steps, Select, focus and every focus move under the chrome report to it: in `.fullHUD`
    /// the raw press adapter is unmounted and focus-engine navigation never reaches `send`, so
    /// without that the chrome auto-hid mid-navigation (user-reported). The debug chip renders
    /// in DEBUG builds only; a corner overlay button was unreachable by the tvOS focus engine.
    let controls: PlayerRemoteControls
    /// Position animation for the scrubber's head and labels; the surface owner decides,
    /// so the HUD and floor bars ride one rule.
    let positionAnimation: Animation?
    #else
    /// The chrome — visibility, menus, the drag-scrub and the double-tap burst — and its
    /// timers, owned by `PlayerView`, which derives the status bar, home indicator and
    /// pull-to-dismiss from it. Every gesture here is one call into it.
    let controls: PlayerTouchControls
    /// True while the pull-to-dismiss drag (and its spring-back) is live. Freezes the
    /// auto-hide: a chrome hide mid-drag collapses the status-bar inset, which would shear
    /// the safe-area-bounded top bar away from the rigidly-translating card. See
    /// `PlayerPullToDismiss`.
    let pullDragging: Bool
    let onDismiss: () -> Void
    #endif
    #if DEBUG
    /// Preview-only: forces the big (iPad-scale) layout at this width regardless of the
    /// running device, so a `#Preview` can render BOTH HUD variants on one iPhone-sim
    /// destination. `nil` at every production call site (the layout derives from `isPad`).
    var previewBigWidth: CGFloat? = nil
    #endif

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if !os(tvOS)
    @Environment(\.displayScale) private var displayScale
    /// The rotate button's screen (see `rotateButton`): it exists off regular × regular, and
    /// there a `.compact` vertical size class means landscape, `.regular` means portrait.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    #if os(tvOS)
    /// tvOS visibility is the reducer's: the HUD is up, or this view is mounted for the floor's
    /// lone bar alone.
    private var controlsVisible: Bool { controls.state.chromeUp }
    /// The remote's scrubs are the reducer's `swipeScrub`; no finger ever holds this bar.
    private var dragScrubbing: Bool { false }
    /// Everything but the bar shows and takes input.
    private var restVisible: Bool { controls.state.chromeUp && !controls.barOwnsScreen }
    /// The bar shows: with the HUD, and on the floor while it scrubs or lands.
    private var barVisible: Bool { controls.state.chromeUp || controls.showsFloorScrubBar }
    /// The bar is being scrubbed: it takes its line playhead and its bubble.
    private var barScrubbing: Bool { !controls.state.chromeUp || controls.barOwnsScreen }
    #else
    private var controlsVisible: Bool { controls.visible }
    private var dragScrubbing: Bool { controls.dragScrubbing }
    private var restVisible: Bool { controls.visible && !controls.dragScrubbing }
    /// The double-tap burst draws the bar alone over the hidden chrome.
    private var barVisible: Bool { controls.visible || controls.shownBurst != nil }
    private var barScrubbing: Bool { controls.dragScrubbing || (!controls.visible && controls.shownBurst != nil) }
    #endif
    private var interaction: PlayerHUDInteraction { controls.interaction }
    private var debugSheet: Binding<Bool> {
        Binding { controls.interaction.debugOpen } set: { controls.debugSheetChanged(open: $0) }
    }
    #if os(tvOS)
    /// Whether the scrub bar holds focus — drives the focused-handle ring and gates
    /// remote left/right into ±10s seek steps.
    @FocusState private var scrubberFocused: Bool
    #endif
    /// The open panel, IDENTITY AND ALL (`nil` = none) — see `PlayerPanel`.
    private var openMenu: PlayerPanel? { interaction.panel }

    /// A menu leaves faster than it arrives, and without the bounce.
    private var menuAnimation: Animation {
        if reduceMotion {
            .chromeToggle
        } else if openMenu == nil {
            .spring(duration: 0.24, bounce: 0)
        } else {
            .spring(duration: 0.35, bounce: 0.15)
        }
    }
    private var menuOpen: Bool { openMenu != nil }
    #if !os(tvOS)
    /// Ties a chip's glass to its menu's, so the chip's container morphs one into the other.
    @Namespace private var menuGlass
    #endif
    private var debugHUD: Bool { interaction.debugOpen }
    /// Non-observable cache of measured control frames in `"hud"` space. Keeping frames out of
    /// `@State` stops HUD slide/shelf animations from invalidating `PlayerControlsView.body` on
    /// every animation frame; only an actively open menu tracks live anchor updates via
    /// `openMenuChipFrame`.
    @State private var frameBox = HUDFrameBox()
    /// Anchor frame of the currently open inline menu, updated only while that menu is open.
    @State private var openMenuChipFrame: CGRect?
    /// Measured content height PER MENU KIND; the inline panel sizes to it. Keyed
    /// because one shared scalar carried the previous menu's height into the next
    /// menu's first frames (audio's tall list sized the short speed panel, which
    /// then snapped down a frame later).
    @State private var panelContentHeights: [PlayerTrackMenuKind: CGFloat] = [:]
    /// The HUD's size in the "hud" coordinate space — the panel's clamp + scale
    /// anchor inputs.
    @State private var hudSize: CGSize = .zero
    #if !os(tvOS)
    /// The status-bar inset, LATCHED while the bar is expected visible: the top bar
    /// pins itself full-bleed and pads by this, so hiding the status bar with the
    /// chrome can't reflow it mid-fade (the show/hide travel was asymmetric — hide
    /// drifted an extra status-bar height). The gate is `statusBarExpectedVisible`,
    /// NOT `inset > 0`: the upward-only ratchet rejected the legitimate 0 of iPhone
    /// landscape, leaving a stale ~59pt portrait inset pushing the bar down for the
    /// whole landscape session. The sides latch by the same gate: on the iPhone Duo's inner
    /// display in landscape the status bar sits in the trailing column, and its collapse slid
    /// the whole HUD under the column mid-fade (see `HUDInsetLatch`).
    @State private var hudInsets = EdgeInsets()
    /// The PHYSICAL window size, from a full-bleed probe: the status bar never changes it.
    /// Feeds `HUDInsetLatch` rule 3 and the iPad metrics base.
    @State private var hudPhysicalSize = CGSize.zero
    #endif

    #if os(tvOS)
    /// The open panel's row focus, keyed by each row's `rowID` (threaded to the rows
    /// via `trackMenuRowFocus` in the environment). Driven PROGRAMMATICALLY on panel
    /// open so first focus lands on the SELECTED row like the system menus —
    /// `prefersDefaultFocus` never applied here (it only matters when nothing has
    /// focus, and opening a panel relocates focus from the just-disabled chip).
    @FocusState private var menuRowFocus: PlayerMenuRow.ID?
    /// Discrete playhead-nearest focus targets, updated by `LivePlayerScrubber` only when the
    /// nearest control ID actually changes — keeping `PlayerControlsView.body` off the per-tick
    /// `vm.virtualFraction` path.
    @State private var playheadChipTarget: ChipRowFocus?
    @State private var playheadTabTarget: PlayerShelfTab?
    #endif
    /// What in the chip row holds focus (tvOS; inert on touch — bound via `tvFocused`).
    /// Written when a panel closes (focus returns to the chip that opened it — Back
    /// must peel one layer, not strand focus) and by the row's `defaultFocus` (focus
    /// moving up from the scrubber lands on the control nearest the playhead, not the
    /// geometric pick).
    @FocusState private var chipRowFocus: ChipRowFocus?
    enum ChipRowFocus: Hashable {
        case previous, next
        case chip(PlayerTrackMenuKind)
    }
    /// What in the tab row holds focus (tvOS). Up out of the cards lands on the open tab, and so
    /// does Back as it closes the shelf.
    @FocusState private var rowFocus: PlayerShelfRowFocus?
    /// The model's open shelf.
    private var openShelf: PlayerShelfTab? { interaction.shelf }
    /// The shelf the layout shows. It opens and closes on the settle spring, and switches from one
    /// tab to another at once, as the cards do.
    @State private var shownShelf: PlayerShelfTab?
    /// The shelf's room, from its sizer: how far the bottom controls sink while it is closed.
    @State private var shelfHeight: CGFloat = 0
    /// Last non-nil season menu title, kept across tab switches so the vacated season chip never
    /// animates its width down to `""` and never mounts at all on single-season shows.
    @State private var cachedSeasonTitle: String?
    /// The top bar shows with the rest of the controls, and gives way to an open shelf.
    private var topBarVisible: Bool { restVisible && shownShelf == nil }
    #if !os(tvOS)
    /// Centre transport visibility: the controls' `showsTransport`.
    private var showsCenterTransport: Bool { controls.showsTransport }
    #endif
    /// Deliberately device-based, not `@Environment(\.appIdiom)` (which is size-class
    /// derived): the phone layout must apply to ALL iPhones, including a regular-width
    /// Pro Max in landscape that reports `.regular` — keying on size class would push it
    /// into the scaled big layout. The big layout's `GeometryReader` already adapts to a
    /// narrowed iPad window, so device idiom is the right axis here.
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    /// An iPhone held upright: too narrow for the chips' words.
    private var narrowCanvas: Bool {
        #if os(tvOS)
        false
        #else
        !isPad && horizontalSizeClass == .compact && verticalSizeClass == .regular
        #endif
    }

    #if !os(tvOS)
    /// The iPad metrics base. The layout reader is safe-area-bounded and its HEIGHT tracks
    /// the status bar, so deriving u from it re-sized the whole HUD mid-fade whenever the bar
    /// hid (scrub entry, chrome hide): the top bar sank, the scrub bar shrank — portrait only,
    /// because landscape's max dimension is the width, which the status bar never touches.
    private var hudPhysicalMax: CGFloat { max(hudPhysicalSize.width, hudPhysicalSize.height) }

    /// The status bar `PlayerView` shows, read off the same chrome: while this is true, the
    /// safe-area reader reports the status bar's REAL inset — including a legitimate 0 in
    /// iPhone landscape — and `HUDInsetLatch` may adopt it. While false, the bar is hidden
    /// by us and its transient 0 must be ignored.
    private var statusBarExpectedVisible: Bool { !controls.statusBarHidden }
    #endif

    /// Directional reveal offset for a chrome section (see `PlayerMetrics.hudSlide`):
    /// the section parks at `distance` while hidden and rides the same retargetable
    /// curve as the fade, so a mid-animation tap reverses position and opacity
    /// together. Zero under Reduce Motion (crossfade only) and on tvOS, where the reducer
    /// owns visibility and the view mounts with it.
    private func revealOffset(_ distance: CGFloat, visible: Bool) -> CGFloat {
        #if os(tvOS)
        0
        #else
        (visible || reduceMotion) ? 0 : distance
        #endif
    }

    var body: some View {
        ZStack {
            #if os(tvOS)
            if restVisible {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { controls.closeAll() }
                    .ignoresSafeArea()
            }
            #else
            // Tap surface: ONE single-tap recognizer, zero recognition delay — every
            // tap-up toggles the chrome the instant it lands, so a lone edge tap flicks
            // the HUD on·off with no delay. Double-tap seek is paired MANUALLY in
            // `PlayerTouchChrome.tap` (timestamp + zone): a count:2 recognizer — even composed
            // `simultaneously` — gated the second tap's delivery by ~0.5s on device while
            // it disambiguated, and `.exclusively` before it delayed the first.
            ZStack {
                Color.clear
                    .contentShape(.rect)
                    .gesture(
                        SpatialTapGesture(coordinateSpace: .local)
                            .onEnded { value in
                                let size = frameBox.tapSurfaceSize.width > 0 ? frameBox.tapSurfaceSize : hudPhysicalSize
                                controls.tap(at: value.location, in: size)
                            }
                    )
                // Hidden the moment playback drops out (track switch → loading
                // scrim) instead of lingering its 0.9s tail over the new scrim. The bar
                // that rides this dome is the HUD's own, at its own spot in the safe area;
                // this full-bleed layer is the dome only, gated on the same `shownBurst`
                // so the two always show and hide together.
                if let flash = controls.shownBurst {
                    let burstSize = frameBox.tapSurfaceSize.width > 0 ? frameBox.tapSurfaceSize : hudPhysicalSize
                    PlayerSeekFlash(
                        direction: flash.direction, label: flash.label,
                        accessibilityLabel: flash.accessibilityLabel,
                        tapPoint: flash.tapPoint, trigger: flash.trigger,
                        metrics: isPad
                            ? PlayerMetrics(width: max(burstSize.width, burstSize.height))
                            : .phone
                    )
                    // A reversal is a new burst: without the identity key the
                    // reused view keeps the old direction's burst clock, so the
                    // opposite dome would snap in mid-march instead of rising.
                    .id(flash.direction)
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                frameBox.tapSurfaceSize = $0
            }
            .ignoresSafeArea()
            #endif

            // Always mounted, opacity-driven per section: a tap mid-fade RETARGETS the
            // running animation from its current value, so show/hide reverses instantly.
            // The old structural `if` + transition re-inserted the subtree and
            // replayed the whole curve on every quick second tap.
            chromeLayer
        }
        #if os(tvOS)
        .animation(.chromeToggle, value: controlsVisible)
        #else
        .animation(.statusBarFade, value: controlsVisible)
        #endif
        .animation(.playerStateCrossfade, value: dragScrubbing)
        .animation(.playerStateCrossfade, value: restVisible)
        // The centre transport swaps with the stall scrim's ring — fade, don't pop.
        .animation(.playerStateCrossfade, value: vm.showsStallScrim)
        #if !os(tvOS)
        // …and fades back in when an in-flight scrub commit lands (the transport
        // is held out through `scrubInFlight` so the paused glyph can't flash).
        .animation(.playerStateCrossfade, value: controls.chrome.scrubInFlight)
        // The hide task is already armed when a pull starts, so it is cancelled on engage and
        // re-armed on release.
        .onChange(of: pullDragging) { _, dragging in controls.pullDragChanged(dragging) }
        #else
        // ONE Back handler for the whole HUD, wherever focus sits: an open panel
        // closes (focus back to its chip); otherwise the HUD folds to the floor.
        .onExitCommand {
            returnFocusToOpeningChip()
            let closingShelf = openMenu == nil ? openShelf : nil
            controls.back()
            if let closingShelf { rowFocus = .tab(closingShelf) }
        }
        .onChange(of: rowFocus) { _, _ in controls.noteActivity() }
        #endif
    }

    // MARK: - Root layout

    @ViewBuilder
    private var chromeLayer: some View {
        ZStack {
            // While a finger scrubs, the gradient scrim gives way to the uniform dim
            // of tvOS swipe-scrub so the lone bar reads clearly over the paused frame.
            // tvOS dims the picture itself (`PlayerRemoteControls.dimsVideo`).
            // An open shelf takes the same dim: its cards and the lifted bar sit over mid-frame,
            // where the gradient is clear.
            if dragScrubbing || shownShelf != nil {
                Color.black.opacity(0.5)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            } else {
                scrim.opacity(restVisible ? 1 : 0)
            }
            Group {
                #if os(tvOS)
                bigControls(.tv)
                #else
                // Both branches latch the status-bar inset while the bar is expected
                // visible — the top bars pin full-bleed and pad by the latched value, so
                // the safe-area collapse when the status bar hides can't reflow them
                // mid-fade (see `HUDInsetLatch`).
                #if DEBUG
                if let previewBigWidth {
                    // Preview seam: render the big layout on the iPhone sim (no latch/probe).
                    bigControls(PlayerMetrics(width: previewBigWidth))
                } else {
                    sizeAdaptiveControls
                }
                #else
                sizeAdaptiveControls
                #endif
                #endif
            }
            #if os(tvOS)
            // The open panel owns the surface: disabling the chrome is the focus containment
            // (disabled views can't take focus, so the engine resolves into the panel and
            // stays there). iPhone and iPad host the menu inside its chip (`hostingMenu`), so
            // there each part of the chrome is disabled on its own.
            .disabled(menuOpen)
            #endif

            #if os(tvOS)
            // The menu presents INLINE: a corner-aligned panel over the chrome (the TV-app
            // replace), not a popover or sheet.
            if let panel = openMenu, let chip = anchorFrame(for: panel.kind) {
                inlineTrackPanel(panel.kind, chip: chip)
            }
            #endif
        }
        .coordinateSpace(name: "hud")
        .onGeometryChange(for: CGSize.self) { $0.size } action: {
            if hudSize != $0 { hudSize = $0 }
        }
        .onChange(of: openMenu) { _, menu in
            openMenuChipFrame = menu.flatMap { frameBox.chipFrames[$0.kind] }
        }
        #if !os(tvOS)
        // Physical-bounds probe for `hudPhysicalMax` — full-bleed, so its size
        // ignores the status bar's comings and goings entirely.
        .background {
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGSize.self) { $0.size } action: {
                    if hudPhysicalSize != $0 { hudPhysicalSize = $0 }
                }
        }
        #endif
        .animation(menuAnimation, value: openMenu)
        .onChange(of: openShelf, initial: true) { old, new in
            guard old == nil || new == nil, old != new else {
                shownShelf = new
                return
            }
            // The shelf leaves faster than it arrives.
            let shelfAnimation: Animation = if reduceMotion {
                .chromeToggle
            } else if new == nil {
                .spring(response: 0.3, dampingFraction: 1)
            } else {
                .organicSettle
            }
            withAnimation(shelfAnimation) { shownShelf = new }
        }
        .onChange(of: controls.seasonMenuTitle, initial: true) { _, title in
            if let title { cachedSeasonTitle = title }
        }
        #if !os(tvOS)
        // Swipe down anywhere on the surface while a shelf is open to close it (not the player,
        // whose pull-to-dismiss stands down while `shelf != nil`). Ignores horizontal card scrolls
        // and vertical scrolls inside an open season menu.
        .simultaneousGesture(
            DragGesture(minimumDistance: 24).onEnded { drag in
                guard shownShelf != nil, openMenu == nil else { return }
                let down = drag.translation.height
                if down > 40, down > abs(drag.translation.width) { controls.closeShelf() }
            }
        )
        #endif
        #if os(tvOS)
        // The raw input adapter that held focus on the floor is unmounted when the HUD
        // appears; claim focus for the scrubber rather than letting the engine pick. The view
        // may already be mounted for the floor's lone bar, where nothing in it takes focus,
        // so the HUD coming up claims it too.
        .defaultFocus($scrubberFocused, true)
        .onChange(of: controls.state.chromeUp) { _, up in if up { scrubberFocused = true } }
        #endif
    }

    #if !os(tvOS)
    /// Big (iPad-scale) vs. phone layout, chosen by device idiom — the production path
    /// `controls` falls into once the (DEBUG-only) `previewBigWidth` preview seam is out
    /// of the picture. Reads `geo.safeAreaInsets` OUTSIDE `HUDInsetLatch` (whose `safeAreaPadding`
    /// modifies inner safe-area insets, so an inner `onGeometryChange(\.safeAreaInsets)` would
    /// feed back into itself).
    @ViewBuilder
    private var sizeAdaptiveControls: some View {
        GeometryReader { geo in
            Group {
                if isPad {
                    bigControls(PlayerMetrics(width: hudPhysicalMax > 0
                                    ? hudPhysicalMax
                                    : max(geo.size.width, geo.size.height)),
                                topInset: hudInsets.top,
                                dragging: pullDragging)
                } else {
                    phoneControls(topInset: hudInsets.top,
                                  dragging: pullDragging)
                }
            }
            .modifier(HUDInsetLatch(insets: geo.safeAreaInsets,
                                    statusBarVisible: statusBarExpectedVisible,
                                    canvas: hudPhysicalSize,
                                    adoptsLandscapeTop: !isPad,
                                    latched: $hudInsets))
        }
    }
    #endif

    /// The TV-app corner-aligned track panel (every platform): the panel's
    /// bottom-left corner sits exactly on the (vacated) chip's bottom-left corner —
    /// replace, not popover, so there's no arrow. When a narrow screen can't fit the
    /// panel rightward, alignment mirrors to the chip's bottom-RIGHT corner so the
    /// corners still meet. It grows out of the chip's own frame (`TrackMenuGrowth`);
    /// content-sized up to a cap.
    /// Horizontal margin the inline track panel clamps against — matches the HUD's own `padX`
    /// so panels align to the chrome edge and never cross the tvOS 80pt overscan inset.
    private var panelEdgeInset: CGFloat {
        #if os(tvOS)
        PlayerMetrics.tv.padX
        #else
        if isPad {
            let maxDim = hudPhysicalMax > 0 ? hudPhysicalMax : max(hudSize.width, hudSize.height)
            return PlayerMetrics(width: maxDim).padX
        }
        return PlayerMetrics.phonePadX
        #endif
    }

    private func menuFrame(_ kind: PlayerTrackMenuKind, chip: CGRect) -> CGRect {
        let inset = panelEdgeInset
        let width = TrackMenuPanelWidth.width(
            for: vm.menu(kind),
            chipWidth: chip.width,
            availableWidth: hudSize.width - inset * 2,
            isPad: isPad
        )
        let fitsTrailing = chip.minX + width + inset <= hudSize.width
        let x = fitsTrailing ? chip.minX : max(chip.maxX - width, inset)
        let height = panelHeight(kind, anchoredTo: chip)
        return CGRect(x: x, y: max(chip.maxY - height, 0), width: width, height: height)
    }

    #if os(tvOS)
    /// A focused chip is a white platter with no glass under it, so there is nothing for the
    /// system to morph from: the menu grows out of the chip's frame by hand.
    private func inlineTrackPanel(_ kind: PlayerTrackMenuKind, chip: CGRect) -> some View {
        let frame = menuFrame(kind, chip: chip)
        return panelMenu(kind, menu: vm.menu(kind))
            // Keyed per OPEN, not per kind, so every open REPLACES the panel instead of
            // morphing it. Kind alone leaked the outgoing panel — and its scroll offset,
            // mid-flight — into a menu opened during the previous one's removal spring; for a
            // same-kind reopen it also handed back a panel that had already seated, so the
            // seat and its `onSeated` first focus never ran again.
            .id(openMenu)
            .transition(.modifier(
                active: TrackMenuGrowth(progress: 0, chip: chip, menu: frame, reduceMotion: reduceMotion),
                identity: TrackMenuGrowth(progress: 1, chip: chip, menu: frame, reduceMotion: reduceMotion)
            ))
    }
    #endif

    private func anchorFrame(for kind: PlayerTrackMenuKind) -> CGRect? {
        if openMenu?.kind == kind, let live = openMenuChipFrame { return live }
        return frameBox.chipFrames[kind]
    }

    private func recordChipFrame(_ kind: PlayerTrackMenuKind, _ rect: CGRect) {
        frameBox.chipFrames[kind] = rect
        if openMenu?.kind == kind, openMenuChipFrame != rect {
            openMenuChipFrame = rect
        }
        #if os(tvOS)
        syncPlayheadTargets(virtualFraction: vm.virtualFraction)
        #endif
    }

    #if !os(tvOS)
    /// Puts a chip and its menu in one glass container, the menu laid over the chip, so the
    /// system morphs the chip's glass into the menu's and back. The container holds this chip
    /// alone: one around the whole HUD would draw every control's glass itself, and glass in
    /// a container ignores the opacity the controls fade by.
    private func hostingMenu(_ kind: PlayerTrackMenuKind, _ chip: some View) -> some View {
        GlassEffectContainer {
            chip
                .glassEffectID(kind, in: menuGlass)
                .overlay(alignment: .topLeading) {
                    if openMenu?.kind == kind, let frame = anchorFrame(for: kind) {
                        openMenuLayer(kind, chip: frame)
                    }
                }
        }
        // Over the chips after it in the row.
        .zIndex(openMenu?.kind == kind ? 1 : 0)
    }

    /// The open menu and, under it, the catcher that closes it from anywhere else on screen.
    /// Both are placed from the chip's corner by layout, not by offset: a container draws
    /// glass where layout put it.
    private func openMenuLayer(_ kind: PlayerTrackMenuKind, chip: CGRect) -> some View {
        let frame = menuFrame(kind, chip: chip)
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        return ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: hudSize.width, height: hudSize.height)
                .contentShape(.rect)
                .onTapGesture { controls.closeMenu() }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Dismiss menu")
                .padding(.leading, -chip.minX)
                .padding(.top, -chip.minY)
            panelMenu(kind, menu: vm.menu(kind))
                // Keyed per open, so a same-kind reopen seats its scroll again.
                .id(openMenu)
                .frame(width: frame.width, height: frame.height)
                // Inside the glass, so the rim morphs with it.
                .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
                .glassEffect(.regular, in: shape)
                .glassEffectID(kind, in: menuGlass)
                .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
                .padding(.leading, frame.minX - chip.minX)
                .padding(.top, frame.minY - chip.minY)
        }
        .transition(.opacity.combined(with: LeavesUntouchable()))
    }

    /// A closing menu stays laid out at full size until its glass has finished morphing back,
    /// and its catcher covers the screen: without this they swallow every tap, the reopening
    /// one included, until the animation ends.
    private struct LeavesUntouchable: Transition {
        func body(content: Content, phase: TransitionPhase) -> some View {
            content.allowsHitTesting(phase != .didDisappear)
        }
    }
    #endif

    /// Content-sized (measured per kind in `TrackMenuPanel`), capped at a fixed
    /// ceiling and at the room above the chip; a 320 fallback covers each kind's
    /// first open before its measurement lands.
    private func panelHeight(_ kind: PlayerTrackMenuKind, anchoredTo chip: CGRect) -> CGFloat {
        let content = panelContentHeights[kind] ?? 320
        #if os(tvOS)
        return min(content, 840, max(chip.maxY - 60, 280))
        #else
        return min(content, 520, max(chip.maxY - 24, 160))
        #endif
    }

    @ViewBuilder
    private func panelMenu(_ kind: PlayerTrackMenuKind, menu: PlayerMenu) -> some View {
        menuList(kind, menu: menu)
        #if os(tvOS)
        // First focus lands on the SELECTED row: assigned programmatically once the panel
        // has seated (see `panelSeatFocus`) — the chrome's disable relocates focus into the
        // panel, and a declarative preference alone loses that race. That seat resolves
        // against the 320pt placeholder viewport only on a kind's FIRST open per
        // `PlayerControlsView` lifetime, since `panelContentHeights` keeps the measurement
        // after that — but on tvOS the controls unmount with the HUD, so every summon is a
        // first open. `defaultFocus` is the fallback that seeds the panel; observed on
        // device it evaluates on first appearance and never re-targets afterwards, contra
        // the doc, which says `.userInitiated` widens evaluation to "user-driven focus
        // navigation as well as automatic changes". Back is handled at the HUD root.
        .environment(\.trackMenuRowFocus, $menuRowFocus)
        .defaultFocus($menuRowFocus, panelFocusRowID(kind), priority: .userInitiated)
        #endif
    }

    /// The panel's `onSeated` hook: on tvOS, land first focus on the row the panel just
    /// scrolled to — `panelSeatRowID` resolves to this same row there, for every kind.
    /// Nil on touch platforms — no focus engine in the inline panel — which keeps this the
    /// only place the tvOS fork lives.
    private func panelSeatFocus(_ kind: PlayerTrackMenuKind) -> (() -> Void)? {
        #if os(tvOS)
        // Never write a nil dismiss into a panel with no focusable row at all (every audio
        // track unsupported): the chrome is disabled and nothing in the panel can take
        // focus, so Back would fire with no focused environment to peel back from.
        { if let id = panelFocusRowID(kind) { menuRowFocus = id } }
        #else
        nil
        #endif
    }


    /// The row the panel actually seats its scroll on. tvOS seats the row it will FOCUS:
    /// audio's unsupported rows are `.disabled` and unfocusable, so the selected row can
    /// differ from the focus target there, and pinning a row focus can't reach leaves the
    /// engine's reveal pulling the offset off the seat. The other three kinds resolve the
    /// same either way; touch platforms have no focus to reconcile and keep the selected row.
    private func panelSeatRowID(_ kind: PlayerTrackMenuKind) -> PlayerMenuRow.ID? {
        #if os(tvOS)
        panelFocusRowID(kind)
        #else
        vm.menu(kind).leadingRowID
        #endif
    }

    #if os(tvOS)
    /// The row the panel should land first focus on: its leading row, except in audio,
    /// where the unsupported rows are `.disabled` and can't take focus.
    private func panelFocusRowID(_ kind: PlayerTrackMenuKind) -> PlayerMenuRow.ID? {
        vm.menu(kind).focusRowID
    }
    #endif

    private var scrim: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.62), location: 0),
                .init(color: .black.opacity(0.26), location: 0.24),
                .init(color: .black.opacity(0.26), location: 0.5),
                .init(color: .black.opacity(0.52), location: 0.72),
                .init(color: .black.opacity(0.8), location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
        .ignoresSafeArea()
        // Don't swallow taps: empty video-area taps must reach the toggle layer beneath.
        .allowsHitTesting(false)
    }

    // MARK: - HUD layout (one metric-parameterized set for phone + big)
    //
    // The transport cluster, top bar, and chip row are ONE builder each, parameterized
    // by `PlayerMetrics` — the phone (`.phone`) and big (`PlayerMetrics(width:)`/`​.tv`)
    // layouts differ only in the metric values those `m.*` accessors resolve (iPhone
    // reads its fixed `phone*` statics; big screens the `u`-scaled formulas) and in
    // `#if os(tvOS)` slices (Close placement, `.focusSection()`, chip default-focus).
    // The one genuine phone/iPad divergence — how the centre transport is mounted — is
    // kept at the two thin assembly callers (`bigControls`/`phoneControls`) below.

    @ViewBuilder
    private func bigControls(_ m: PlayerMetrics, topInset: CGFloat = 0, dragging: Bool = false) -> some View {
        // Everything but the bar fades while it is scrubbed, leaving the lone bar over the dim.
        topBar(m, topInset: topInset, dragging: dragging)
            .disabled(menuOpen)
            .modifier(RestOfTheControls(visible: topBarVisible))

        #if !os(tvOS)
        centerTransport(m)
        #endif

        bottomStack(m)
    }

    #if !os(tvOS)
    /// Faded rather than removed, so a stall that comes and goes retargets one set of buttons
    /// and never crossfades two.
    private func centerTransport(_ m: PlayerMetrics) -> some View {
        FoldClearingCenter(footprint: m.transportFootprint) { transportCluster(m) }
            .opacity(showsCenterTransport ? 1 : 0)
            .disabled(!showsCenterTransport || menuOpen)
            .allowsHitTesting(showsCenterTransport)
            .animation(.playerStateCrossfade, value: showsCenterTransport)
            .modifier(RestOfTheControls(visible: restVisible))
    }
    #endif

    #if !os(tvOS)
    @ViewBuilder
    private func phoneControls(topInset: CGFloat, dragging: Bool) -> some View {
        let m = PlayerMetrics.phone
        // Same collapse as the big layout: only the bar survives a scrub.
        topBar(m, topInset: topInset, dragging: dragging)
            .disabled(menuOpen)
            .modifier(RestOfTheControls(visible: topBarVisible))

        centerTransport(m)

        bottomStack(m)
    }
    #endif

    /// The bottom of the controls, stacked up from the edge: the shelf, the tabs, the bar with
    /// its times, and the chips. The shelf's room is always in the stack; closed, the whole stack
    /// sinks by it, which puts the tabs at the edge and the room below the screen. Opening and
    /// closing move that one offset, and the geometry group makes the stack the thing that moves:
    /// without it each drawn view animates its own frame, and a card inserted mid-flight has no
    /// frame to animate from, so it lands where the shelf will stop while the tabs are still
    /// under it. The tab row holds its height with no tabs, so the bar rests at `scrubberBottom`
    /// either way.
    private func bottomStack(_ m: PlayerMetrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            chipRow(m)
                .modifier(ShelfInert(inert: shownShelf != nil))
                .modifier(RestOfTheControls(visible: restVisible))
                // The scrub bubble rises into the chips' place, so a grab clears them ahead
                // of it; the release keeps the shared crossfade.
                .transaction(value: restVisible) {
                    if barVisible, barScrubbing { $0.animation = .easeOut(duration: 0.1) }
                }
                .padding(.bottom, m.chipBarGap)
                // An open menu reaches over the bar and the tabs under it.
                .zIndex(menuOpen && openMenu?.kind != .seasons ? 1 : 0)
            bar(m)
                .disabled(menuOpen)
                .padding(.bottom, m.barTabGap)
            shelfArea(m)
                .modifier(RestOfTheControls(visible: restVisible))
        }
        .padding(.bottom, m.tabRowBottom)
        .geometryGroup()
        .offset(y: shownShelf == nil ? shelfHeight + m.tabShelfGap : 0)
        // Reduce Motion: the stack takes its new place at once; the dim behind it still fades.
        .transaction(value: shownShelf) { if reduceMotion { $0.animation = nil } }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    /// The tabs under the bar's times, and the shelf the open one shows under them.
    private func shelfArea(_ m: PlayerMetrics) -> some View {
        let tabs = controls.shelfTabs
        // The tabs mark the shown shelf, not the model's: their marks switch at once, but only
        // inside the update that moves the row.
        let seasonMenuTitle = shownShelf == .episodes ? controls.seasonMenuTitle : nil
        return VStack(alignment: .leading, spacing: m.tabShelfGap) {
            PlayerShelfTabs(tabs: tabs, open: shownShelf, metrics: m, focus: $rowFocus,
                            onTabFrame: tabFrameRecorder,
                            choose: { controls.choose($0) }, menuOpen: menuOpen) {
                // Mounted once a multi-season series reports its season title, and hidden via
                // `isVacated` rather than removed so it never arrives mid-move or shrinks to `""`.
                if let title = seasonMenuTitle ?? cachedSeasonTitle {
                    let shows = seasonMenuTitle != nil && !isVacated(.seasons)
                    let chip = PlayerGlassChip(systemImage: nil, label: title, trailingSystemImage: "chevron.down",
                                    isVacated: !shows, metrics: m,
                                    accessibilityLabel: "\(PlayerTrackMenuKind.seasons.accessibilityTitle), \(title)") {
                        controls.open(.seasons)
                    }
                    .modifier(FrameAnchor(key: PlayerTrackMenuKind.seasons) { recordChipFrame($0, $1) })
                    .tvFocused($rowFocus, equals: .seasons)
                    .disabled(!shows || menuOpen)
                    #if os(tvOS)
                    chip
                    #else
                    hostingMenu(.seasons, chip)
                    #endif
                }
            }
            .frame(height: m.tabHeight)
            .padding(.horizontal, m.padX)
            // The season menu reaches over the shelf under the tabs.
            .zIndex(openMenu?.kind == .seasons ? 1 : 0)
            #if os(tvOS)
            // Up out of the open shelf lands on its own tab; down from the bar, on the tab
            // nearest the playhead.
            .focusSection()
            .defaultFocus($rowFocus, (openShelf ?? playheadTabTarget ?? tabs.first).map { .tab($0) }, priority: .userInitiated)
            .onChange(of: tabs) { _, _ in syncPlayheadTargets(virtualFraction: vm.virtualFraction) }
            #endif
            PlayerShelfSizer(metrics: m)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    if shelfHeight != $0 { shelfHeight = $0 }
                }
                .overlay(alignment: .topLeading) {
                    if let tab = shownShelf {
                        PlayerShelf(tab: tab, vm: vm, session: session, metrics: m,
                                    play: { controls.play($0) }, seek: { controls.seek(to: $0) })
                            .id(tab)
                            .transition(.opacity)
                            .disabled(menuOpen)
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .offset(y: revealOffset(m.hudSlide, visible: controlsVisible))
    }

    private var tabFrameRecorder: ((PlayerShelfTab, CGRect) -> Void)? {
        #if os(tvOS)
        return { tab, rect in
            frameBox.tabFrames[tab] = rect
            syncPlayheadTargets(virtualFraction: vm.virtualFraction)
        }
        #else
        return nil
        #endif
    }

    /// The one bar, isolated into `LivePlayerScrubber` so high-frequency playback clock ticks
    /// (`vm.currentPosition`, `vm.bufferedTo`, `vm.timeReadout`, `vm.virtualFraction`) never
    /// invalidate `PlayerControlsView.body` or its chips/buttons/top bar.
    @ViewBuilder
    private func bar(_ m: PlayerMetrics) -> some View {
        #if os(tvOS)
        LiveTVPlayerScrubber(
            vm: vm,
            controls: controls,
            metrics: m,
            barScrubbing: barScrubbing,
            positionAnimation: positionAnimation,
            scrubberFocused: $scrubberFocused,
            onScrubberFrame: { rect in
                frameBox.scrubberFrame = rect
                syncPlayheadTargets(virtualFraction: vm.virtualFraction)
            },
            onFractionChanged: { fraction in
                syncPlayheadTargets(virtualFraction: fraction)
            }
        )
        .padding(.horizontal, m.scrubberInsetX)
        .opacity(barVisible ? 1 : 0)
        .modifier(ShelfInert(inert: shownShelf != nil))
        #else
        LiveTouchPlayerScrubber(
            vm: vm,
            controls: controls,
            metrics: m,
            barVisible: barVisible,
            controlsVisible: controlsVisible,
            dragScrubbing: dragScrubbing,
            barScrubbing: barScrubbing,
            pullDragging: pullDragging,
            reduceMotion: reduceMotion,
            displayScale: displayScale
        )
        .allowsHitTesting(controlsVisible)
        .modifier(ShelfInert(inert: shownShelf != nil))
        .offset(y: revealOffset(m.hudSlide, visible: barVisible))
        #endif
    }

    // MARK: - Shared HUD builders

    /// Top bar — Close · title · AirPlay/PiP pill (tvOS: title only; Back closes and the pill
    /// doesn't exist there).
    @ViewBuilder
    private func topBar(_ m: PlayerMetrics, topInset: CGFloat, dragging: Bool) -> some View {
        // An upright phone's bar is too narrow to share with a title, and has empty black under
        // it: there the title takes its own full-width row below the buttons.
        VStack(alignment: .leading, spacing: m.topBarGap) {
            HStack(spacing: m.topBarGap) {
                #if !os(tvOS)
                PlayerRoundButton(systemImage: "chevron.down", size: m.closeSize, iconScale: 0.46,
                                  accessibilityLabel: "Close") { onDismiss() }
                #endif
                if !narrowCanvas { titleText(m) }
                Spacer(minLength: m.topBarSpacerMin)
                #if !os(tvOS)
                if vm.isVideoAirPlayAvailable || vm.isPiPAvailable {
                    PlayerSplitPill(metrics: m, airPlayAvailable: vm.isVideoAirPlayAvailable,
                                    pipAvailable: vm.isPiPAvailable) { controls.startPiP() }
                }
                rotateButton(m)
                #endif
            }
            if narrowCanvas { titleText(m) }
        }
        .padding(.horizontal, m.padX)
        // The top bar must ride the pull-to-dismiss card RIGIDLY yet not twitch when the
        // status bar toggles on auto-hide — which pull opposite ways. `ignoresSafeArea(.top)`
        // + latched inset is twitch-free (window-fixed) but SHEARS under the card offset;
        // safe-area-bounded rides the offset but twitches. So SWITCH on `dragging`: the
        // status bar is FROZEN visible during a drag, so the live inset == the latched inset
        // and the two modes share the exact resting spot — the switch is seamless.
        //   • not dragging → `ignoresSafeArea(.top)` + `topBarTop + latched`  (original)
        //   • dragging     → safe-area-bounded (`edges: []`) + `topBarTop`    (rigid)
        // tvOS keeps the plain safe-area path (no status bar): `dragging` false, `topInset` 0.
        .padding(.top, m.topBarTop + (dragging ? 0 : topInset))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .offset(y: revealOffset(-m.hudSlide, visible: controlsVisible))
        #if !os(tvOS)
        .ignoresSafeArea(edges: dragging ? [] : .top)
        #endif
    }

    #if !os(tvOS)
    /// Orientation toggle, docked in the top bar beside the AirPlay/PiP pill. The player
    /// follows the device (see `OrientationController`), so this exists to force the other
    /// side when the system rotation lock is on, or the user just wants it — in portrait it
    /// offers landscape, in landscape it offers portrait. Only the phone is orientation-managed;
    /// within it the button keys on the screen: a regular × regular canvas (the iPhone Duo's open
    /// inner display) plays fine any way up.
    /// Icon-only circular glass, sized to row with the split pill.
    @ViewBuilder
    private func rotateButton(_ m: PlayerMetrics) -> some View {
        let regularCanvas = horizontalSizeClass == .regular && verticalSizeClass == .regular
        if !isPad, !regularCanvas {
            // Off a regular canvas, a `.regular` vertical size class is portrait: offer landscape.
            let toLandscape = verticalSizeClass == .regular
            PlayerRoundButton(
                systemImage: toLandscape ? "rectangle.landscape.rotate" : "rectangle.portrait.rotate",
                size: m.splitPillHeight, iconScale: 0.42,
                accessibilityLabel: toLandscape ? "Rotate to Landscape" : "Rotate to Portrait"
            ) {
                controls.reveal()
                // `.landscapeLeft` = Dynamic Island on the RIGHT (the plist docs name these by
                // the home-button side, camera opposite) — the user's stated grip. A single
                // side, not `.landscape`: under an active rotation lock UIKit has no reliable
                // physical side to prefer, and letting it pick landed the island on the left.
                OrientationController.shared.rotatePlayer(to: toLandscape ? .landscapeLeft : .portrait)
            }
        }
    }
    #endif

    /// Player title. iPhone rides Dynamic Type off a 17pt headline; big screens scale a
    /// fixed size from `u` (a `scaledFont` at 10 feet would swing wildly with the accessibility
    /// setting on a canvas that's already distance-anchored).
    /// On its own row on an upright phone, the title may take a second line.
    private func titleText(_ m: PlayerMetrics) -> some View {
        let isPhone = m.deviceClass == .phone
        return VStack(alignment: .leading, spacing: 2) {
            Group {
                if isPhone {
                    Text(vm.title).scaledFont(17, relativeTo: .headline, weight: .bold)
                } else {
                    Text(vm.title).font(.player(m.titleSize, weight: .bold))
                }
            }
            .foregroundStyle(.white)
            .lineLimit(narrowCanvas ? 2 : 1)
            if let context = vm.titleContext {
                HStack(spacing: 0) {
                    Text(context.series)
                    if let season = context.seasonSuffix {
                        Text(season).fixedSize()
                    }
                }
                .font(.playerTitleContext(bigScreenSize: isPhone ? nil : m.titleContextSize))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private func previousButton(size: CGFloat) -> some View {
        if let previous = vm.previousButton {
            PlayerRoundButton(systemImage: "backward.end.fill", size: size, iconScale: 0.42,
                              isEnabled: previous.isEnabled,
                              accessibilityLabel: previous.accessibilityLabel) { controls.playPrevious() }
                .tvFocused($chipRowFocus, equals: .previous)
                #if os(tvOS)
                .modifier(FrameAnchor(key: ChipRowFocus.previous) {
                    frameBox.listStepFrames[$0] = $1
                    syncPlayheadTargets(virtualFraction: vm.virtualFraction)
                })
                #endif
        }
    }

    @ViewBuilder
    private func nextButton(size: CGFloat) -> some View {
        if let next = vm.nextButton {
            PlayerRoundButton(systemImage: "forward.end.fill", size: size, iconScale: 0.42,
                              isEnabled: next.isEnabled,
                              accessibilityLabel: next.accessibilityLabel) { controls.playNext() }
                .tvFocused($chipRowFocus, equals: .next)
                #if os(tvOS)
                .modifier(FrameAnchor(key: ChipRowFocus.next) {
                    frameBox.listStepFrames[$0] = $1
                    syncPlayheadTargets(virtualFraction: vm.virtualFraction)
                })
                #endif
        }
    }

    #if !os(tvOS)
    /// Centre transport cluster — previous · play/pause · next (the ±10s skip is the
    /// double-tap thirds). A video with no list around it shows play/pause alone.
    @ViewBuilder
    private func transportCluster(_ m: PlayerMetrics) -> some View {
        GlassEffectContainer(spacing: Space.s8) {
            HStack(spacing: m.transportGap) {
                previousButton(size: m.transportSkip)
                // Intent, not the engine mirror: it flips on the press frame and no beat can
                // move it, so the glyph stops flickering through a scrub commit's transient
                // pause/seek/resume beats without any latch pinning it.
                PlayerRoundButton(systemImage: vm.desiredPlaying ? "pause.fill" : "play.fill", size: m.transportPlay,
                                  iconScale: 0.46,
                                  accessibilityLabel: vm.playPauseButton.accessibilityLabel) { controls.togglePlayPause() }
                nextButton(size: m.transportSkip)
            }
        }
    }
    #endif

    /// Control row — chips above the track's trailing end, each opening its menu in place; on
    /// tvOS previous and next sit at its leading end. NO
    /// `GlassEffectContainer`: the container renders member glass in its own layer and reads
    /// markedly glassier than the standalone top-bar buttons (and on tvOS a focused chip's lift
    /// left the container-drawn capsule behind as a ghost).
    @ViewBuilder
    private func chipRow(_ m: PlayerMetrics) -> some View {
        HStack(spacing: m.chipRowGap) {
            #if os(tvOS)
            // Gated by the stable `supportsListNavigation`, so a pressed, focused button is
            // never removed mid-flight under the focus engine; at the list's ends it disables.
            previousButton(size: m.chipHeight)
            nextButton(size: m.chipHeight)
            #endif
            Spacer(minLength: 0)
            chips(m)
        }
        .padding(.horizontal, m.padX)
        // On the row, not the chip: a label that changes width moves its own glass and its
        // neighbours on one spring.
        .animation(reduceMotion ? .chromeToggle : .organicSettle, value: vm.chips(narrow: narrowCanvas).map(\.label))
        #if os(tvOS)
        // Focus moving UP from the full-width scrubber lands on the control nearest the
        // playhead dot — where the user is already looking — not the engine's geometric
        // pick. The target is refreshed discretely by `LiveTVPlayerScrubber` so playback ticks
        // don't invalidate `PlayerControlsView.body`.
        .focusSection()
        .defaultFocus($chipRowFocus, playheadChipTarget, priority: .userInitiated)
        .onChange(of: vm.previousButton?.isEnabled) { _, _ in syncPlayheadTargets(virtualFraction: vm.virtualFraction) }
        .onChange(of: vm.nextButton?.isEnabled) { _, _ in syncPlayheadTargets(virtualFraction: vm.virtualFraction) }
        .onChange(of: vm.chips.map(\.menu)) { _, _ in syncPlayheadTargets(virtualFraction: vm.virtualFraction) }
        // Focus moving along the row is HUD navigation — re-arm the auto-hide (these moves
        // never reach `send`, and directional clicks don't reliably hit the window press
        // sentinel that feeds the timer otherwise).
        .onChange(of: chipRowFocus) { _, _ in controls.noteActivity() }
        #endif
        .offset(y: revealOffset(m.hudSlide, visible: controlsVisible))
    }

    // MARK: - Chips (shared)

    /// The chip has handed its spot to the open inline panel (see
    /// `PlayerGlassChip.isVacated`).
    private func isVacated(_ kind: PlayerTrackMenuKind) -> Bool {
        openMenu?.kind == kind
    }

    /// Pure playhead-nearest pick over measured controls in row order; a tie goes to the
    /// earlier one, so the pick never depends on a dictionary's order. Kept outside `#if os(tvOS)`
    /// so `ChipFocusProperties` runs on the iOS simulator test host too.
    nonisolated static func nearest<Key>(playheadX: CGFloat, in row: [(key: Key, frame: CGRect)]) -> Key? {
        row.min { abs($0.frame.midX - playheadX) < abs($1.frame.midX - playheadX) }?.key
    }

    #if os(tvOS)
    /// Recomputes the discrete playhead-nearest chip and tab targets from the cached frames and
    /// writes `@State` ONLY when the winning target actually changes (~3–4× per movie).
    private func syncPlayheadTargets(virtualFraction: Double) {
        let scrubberRect = frameBox.scrubberFrame
        let playheadX: CGFloat? = scrubberRect.width > 0
            ? scrubberRect.minX + virtualFraction * scrubberRect.width
            : nil

        var chipRow: [(key: ChipRowFocus, frame: CGRect)] = []
        if vm.previousButton?.isEnabled == true, let frame = frameBox.listStepFrames[.previous] {
            chipRow.append((.previous, frame))
        }
        if vm.nextButton?.isEnabled == true, let frame = frameBox.listStepFrames[.next] {
            chipRow.append((.next, frame))
        }
        chipRow += vm.chips.compactMap { chip in
            frameBox.chipFrames[chip.menu].map { (key: .chip(chip.menu), frame: $0) }
        }
        let nextChip = playheadX.flatMap { Self.nearest(playheadX: $0, in: chipRow) } ?? chipRow.last?.key
        if playheadChipTarget != nextChip { playheadChipTarget = nextChip }

        let tabs = controls.shelfTabs
        let tabRow = tabs.compactMap { tab in frameBox.tabFrames[tab].map { (key: tab, frame: $0) } }
        let nextTab = playheadX.flatMap { Self.nearest(playheadX: $0, in: tabRow) } ?? tabs.first
        if playheadTabTarget != nextTab { playheadTabTarget = nextTab }
    }
    #endif

    /// The model's chips (`PlayerViewModel.chips`): absent until playback is ready, then a
    /// complete set, so the row lays out once in its final shape.
    @ViewBuilder
    private func chips(_ m: PlayerMetrics) -> some View {
        ForEach(vm.chips(narrow: narrowCanvas)) { chip in
            let glassChip = PlayerGlassChip(systemImage: Self.glyph(chip.menu), label: chip.label, sub: chip.detail,
                            isVacated: isVacated(chip.menu),
                            isLoading: chip.isLoading, failureTick: chip.failureCount,
                            metrics: m, accessibilityLabel: chip.accessibilityLabel) {
                controls.open(chip.menu)
            }
            .modifier(FrameAnchor(key: chip.menu) { recordChipFrame($0, $1) })
            .tvFocused($chipRowFocus, equals: .chip(chip.menu))
            .disabled(menuOpen)
            #if os(tvOS)
            glassChip
            #else
            hostingMenu(chip.menu, glassChip)
            #endif
        }
        #if DEBUG
        PlayerGlassChip(systemImage: "ladybug", label: nil,
                        isActive: debugHUD, metrics: m, accessibilityLabel: "Debug info") {
            controls.debugSheetChanged(open: true)
        }
        .disabled(menuOpen)
        .trackPresentation(isPresented: debugSheet) { debugMenuList }
        #endif
    }

    private static func glyph(_ menu: PlayerTrackMenuKind) -> String {
        switch menu {
        case .audio: "waveform"
        case .subtitles: "captions.bubble"
        case .speed: "timer"
        case .seasons: "chevron.down"
        }
    }

    #if DEBUG
    /// The live debug panel — the one chip still presented as a sheet/popover
    /// (`trackPresentation`); the track menus moved to `inlineTrackPanel`. Brings
    /// its own glass: DebugInfoOverlay is a List, so `TrackMenuPanel`'s
    /// outer ScrollView would nest-scroll.
    @ViewBuilder
    private var debugMenuList: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        DebugInfoOverlay(vm: vm) { controls.debugSheetChanged(open: false) }
            // A List has no height of its own, and the popover takes the ideal size.
            .frame(idealWidth: 440, idealHeight: 560)
            .frame(maxHeight: 560)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .glassEffect(.regular, in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
    }
    #endif

    // MARK: - Track menus

    /// Every track panel is the same wiring around a different list: the seat row, the
    /// height report and the seat-focus hook all derive from the kind alone. Filled here so
    /// the four builders below carry only their content — and so a fifth menu can't be added
    /// with one of the three quietly missing.
    private func trackMenuPanel(
        _ kind: PlayerTrackMenuKind,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        TrackMenuPanel(
            kind: kind,
            leadingRowID: panelSeatRowID(kind),
            onContentHeightChange: { panelContentHeights[kind] = $0 },
            onSeated: panelSeatFocus(kind),
            content: content
        )
    }

    private func menuList(_ kind: PlayerTrackMenuKind, menu: PlayerMenu) -> some View {
        trackMenuPanel(kind) {
            TrackMenuRows(menu: menu) { row in
                returnFocusToOpeningChip()
                controls.pick(row)
            }
        }
    }

    /// A row pick or Back hands focus to the chip that opened the panel (focus must never strand
    /// in the vacated spot). The opening chip can be gone by close time — a track-switch
    /// re-buffer takes the chip row down while its panel is up — so the speed chip, always
    /// present, takes it instead.
    ///
    /// No `menuRowFocus = nil` here: it would land in the SAME update as the chip claim with no
    /// defined order between them, and a dismiss landing last drops the peel-back to the opening
    /// chip onto the playhead-nearest `defaultFocus`. Clearing it is also redundant — closing the
    /// panel takes it away, and SwiftUI drops a `FocusState` whose focused view is gone.
    private func returnFocusToOpeningChip() {
        #if os(tvOS)
        switch openMenu?.kind {
        case .seasons?: rowFocus = .seasons
        case let kind?: chipRowFocus = .chip(vm.chips.contains { $0.menu == kind } ? kind : .speed)
        case nil: break
        }
        #endif
    }
}

// MARK: - Debug overlay presentation

/// The DEBUG chip's presentation (the four track menus are `inlineTrackPanel`
/// on every platform): a focus-driven sheet on tvOS — focusable + scrollable by
/// the remote — a popover on iPad regular, a bottom sheet on iPhone compact,
/// gated so the two touch paths never race.
private struct TrackPresentation<MenuContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    var detents: Set<PresentationDetent> = [.medium, .large]
    @ViewBuilder var menu: () -> MenuContent

    @Environment(\.horizontalSizeClass) private var hSize

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.sheet(isPresented: $isPresented) {
            menu().presentationDetents(detents)
        }
        #else
        content
            .popover(isPresented: gated(whenRegular: true)) {
                menu().preferredColorScheme(.dark).presentationBackground(.clear)
            }
            .sheet(isPresented: gated(whenRegular: false)) {
                menu()
                    .preferredColorScheme(.dark)
                    .presentationDetents(detents)
                    .presentationDragIndicator(.visible)
                    .presentationBackground(.clear)
            }
        #endif
    }

    private func gated(whenRegular: Bool) -> Binding<Bool> {
        Binding(
            get: { isPresented && (hSize == .regular) == whenRegular },
            set: { isPresented = $0 }
        )
    }
}

/// While a shelf is open, everything but the tabs and the shelf dims and takes no input. Disabled,
/// not just untouchable: interactive glass answers a long press under `allowsHitTesting(false)`.
private struct ShelfInert: ViewModifier {
    let inert: Bool

    func body(content: Content) -> some View {
        content
            .opacity(inert ? 0.35 : 1)
            .allowsHitTesting(!inert)
            .disabled(inert)
    }
}

/// Everything in the controls but the bar: it fades as one group, and while hidden takes no
/// touch, and on tvOS no focus, while staying mounted so the focus engine keeps its map.
private struct RestOfTheControls: ViewModifier {
    let visible: Bool

    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            #if os(tvOS)
            .disabled(!visible)
            #endif
    }
}

#if !os(tvOS)
/// Latches the safe-area insets the HUD lays out by, so hiding the status bar with the chrome
/// can't reflow it mid-fade. The top inset pads the full-bleed top bars; the sides are dropped
/// live and re-added latched, so the full-bleed layers (scrim, centre transport) still span the
/// screen. Three rules:
/// 1. While the status bar is expected visible, adopt EVERY reported inset —
///    including a top of 0, which is legitimate in iPhone landscape (the old `inset > 0`
///    ratchet rejected it and left a stale ~59pt portrait inset pushing the bar
///    down until the next portrait rotation). Safe-area changes arrive as ONE
///    discrete old→new event per status-bar toggle, so this can reposition at
///    most once — never follow the bar's slide animation.
/// 2. While we hid the bar ourselves (chrome hidden / drag-scrub), keep the last
///    value: the transient collapse mid-fade is exactly what the latch exists to
///    ignore. There is deliberately NO re-read when visibility flips back on — at
///    that instant the insets still read the hidden state, and adopting them
///    dropped the top bar a status-bar height during every scrub release (the
///    post-review regression).
/// 3. A new canvas while the bar is hidden (a rotation, or the iPhone Duo folding onto the
///    other display) adopts what rule 2 would keep stale. The sides always adopt: the Dynamic
///    Island moves to a side in landscape, the Duo's displays reserve different columns, and
///    iPhone landscape shows no status bar whose return would correct them. The top adopts
///    only on rotation TO landscape on iPhone, whose landscape truth is always 0 (a hidden
///    rotation reports 0 → 0, which rule 1 can't see). iPad skips the top: its portrait and
///    landscape insets are equal, so the kept value is already right and adopting a
///    hidden-state 0 would only add a settle.
private struct HUDInsetLatch: ViewModifier {
    let insets: EdgeInsets
    let statusBarVisible: Bool
    /// From the FULL-BLEED physical probe, not the safe-bounded reader — the
    /// safe-bounded size tracks the status bar, and its w>h flips spuriously
    /// in near-square Stage Manager windows.
    let canvas: CGSize
    /// iPhone only (`!isPad`): see rule 3.
    let adoptsLandscapeTop: Bool
    @Binding var latched: EdgeInsets

    func body(content: Content) -> some View {
        content
            .latchedSides(latched)
            .onChange(of: insets, initial: true) { _, value in
                if statusBarVisible, latched != value { latched = value }
            }
            .onChange(of: canvas) { old, new in
                let toLandscape = new.width > new.height && old.width <= old.height
                let next = EdgeInsets(
                    top: toLandscape && adoptsLandscapeTop ? insets.top : latched.top,
                    leading: insets.leading,
                    bottom: latched.bottom,
                    trailing: insets.trailing
                )
                if latched != next { latched = next }
            }
    }
}

private extension View {
    /// Drops the live side insets and re-adds the latched ones, so a layer that must line up
    /// with the HUD (the double-tap seek bar) lays out in the same rect while the bar is hidden.
    func latchedSides(_ insets: EdgeInsets) -> some View {
        safeAreaPadding(.leading, insets.leading)
            .safeAreaPadding(.trailing, insets.trailing)
            .ignoresSafeArea(.container, edges: .horizontal)
    }
}
#endif

/// Non-observable cache of measured HUD frames in `"hud"` space so geometry changes during slide
/// and shelf animations never invalidate `PlayerControlsView.body`.
@MainActor
private final class HUDFrameBox {
    var chipFrames: [PlayerTrackMenuKind: CGRect] = [:]
    #if os(tvOS)
    var scrubberFrame: CGRect = .zero
    var listStepFrames: [PlayerControlsView.ChipRowFocus: CGRect] = [:]
    var tabFrames: [PlayerShelfTab: CGRect] = [:]
    #else
    var tapSurfaceSize: CGSize = .zero
    #endif
}

#if os(tvOS)
/// Isolated tvOS scrubber subview so playback ticks (`vm.currentPosition`, `vm.bufferedTo`,
/// `vm.virtualFraction`, `vm.seekSpan`, `vm.scrubPreview`) only update the progress bar and never
/// invalidate `PlayerControlsView.body`.
private struct LiveTVPlayerScrubber: View {
    let vm: PlayerViewModel
    let controls: PlayerRemoteControls
    let metrics: PlayerMetrics
    let barScrubbing: Bool
    let positionAnimation: Animation?
    let scrubberFocused: FocusState<Bool>.Binding
    let onScrubberFrame: (CGRect) -> Void
    let onFractionChanged: (Double) -> Void

    var body: some View {
        let fraction = vm.virtualFraction
        let positionValue = vm.scrubberAccessibilityValue
        let showsBubble = controls.showsHUDScrubBubble || controls.showsFloorScrubBubble
        Button {
            controls.send(.select)
        } label: {
            PlayerProgressBar(vm: vm, metrics: metrics,
                              mode: barScrubbing ? .scrub : scrubberFocused.wrappedValue ? .focused : .normal,
                              playhead: .line,
                              showsBubble: showsBubble,
                              scrubDigitRoll: PlayerProgressBar.stepSpring)
        }
        .buttonStyle(TVQuietButtonStyle(pressedOpacity: 0.9))
        .disabled(!controls.state.chromeUp || controls.shelfOwnsScreen)
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text(positionValue))
        .focused(scrubberFocused)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("hud")) } action: { onScrubberFrame($0) }
        .onChange(of: fraction, initial: true) { _, newValue in onFractionChanged(newValue) }
        .animation(.chromeToggle, value: scrubberFocused.wrappedValue)
        .animation(.playerStateCrossfade, value: showsBubble)
        .animation(positionAnimation, value: fraction)
        .onMoveCommand { direction in
            switch direction {
            case .left: controls.step(.left)
            case .right: controls.step(.right)
            default: break
            }
        }
        .onChange(of: scrubberFocused.wrappedValue) { _, focused in controls.scrubberFocusChanged(focused) }
    }
}
#else
/// Isolated touch scrubber subview so playback ticks never invalidate `PlayerControlsView.body`,
/// and clean-screen playback (HUD hidden past its fade and double-tap window) unsubscribes from
/// `vm`'s live clock completely until the HUD or a double-tap burst appears — while staying
/// mounted when VoiceOver or Switch Control is active so the adjustable playback element remains
/// reachable on a clean screen.
private struct LiveTouchPlayerScrubber: View {
    let vm: PlayerViewModel
    let controls: PlayerTouchControls
    let metrics: PlayerMetrics
    let barVisible: Bool
    let controlsVisible: Bool
    let dragScrubbing: Bool
    let barScrubbing: Bool
    let pullDragging: Bool
    let reduceMotion: Bool
    let displayScale: CGFloat

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled
    @State private var tracksLiveClock = true

    private var keepMounted: Bool {
        barVisible || tracksLiveClock || voiceOverEnabled || switchControlEnabled
    }

    var body: some View {
        ZStack {
            // Always reserve the exact bar height so mounting/unmounting `liveBar` never shifts
            // the HUD layout, and clean-screen playback reads zero `@Observable` properties of `vm`.
            Color.clear.frame(height: metrics.progressHeight)
            if keepMounted {
                liveBar
                    .transition(.opacity)
            }
        }
        .animation(.statusBarFade, value: keepMounted)
        .onChange(of: barVisible) { _, visible in
            if visible { tracksLiveClock = true }
        }
        .task(id: barVisible) {
            guard !barVisible else { return }
            // Wait past the 300ms `.statusBarFade` HUD hide fade and double-tap window so a
            // second tap on a just-hidden HUD hits the still-mounted bar and glides smoothly.
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled {
                tracksLiveClock = false
            }
        }
    }

    private var liveBar: some View {
        let burst = controlsVisible ? nil : controls.shownBurst
        let bursting = barScrubbing && !dragScrubbing
        let positionValue = vm.scrubberAccessibilityValue
        return TimelineView(.animation(paused: reduceMotion || burst == nil)) { context in
            PlayerProgressBar(
                vm: vm, metrics: metrics,
                mode: barScrubbing ? .scrub : .normal, playhead: .line, showsBubble: barScrubbing,
                scrubDigitRoll: bursting ? PlayerProgressBar.stepSpring : nil,
                onScrubChanged: { controls.scrubDragged(to: $0) },
                onScrubEnded: { controls.scrubEnded(at: $0) },
                reportsPullExclusion: controlsVisible,
                suspendPullExclusion: pullDragging
            )
            .animation(.playerStateCrossfade, value: barScrubbing)
            .animation(bursting ? PlayerProgressBar.stepSpring : nil, value: vm.virtualFraction)
            .onAppear { vm.previewTargetPixelHeight = Int(ceil(metrics.scrubPreviewHeight * displayScale)) }
            .onChange(of: displayScale) { _, scale in
                vm.previewTargetPixelHeight = Int(ceil(metrics.scrubPreviewHeight * scale))
            }
            .accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue(Text(positionValue))
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityAdjustableAction { direction in
                controls.adjustScrubBar(direction == .increment ? .forward : .backward)
            }
            .padding(.horizontal, metrics.scrubberInsetX)
            .opacity(barOpacity(burst: burst, at: context.date))
        }
    }

    private func barOpacity(burst: PlayerSeekBurst?, at date: Date) -> Double {
        if controlsVisible { return 1 }
        guard let burst else { return 0 }
        return reduceMotion ? 1 : PlayerSeekFlash.envelope(
            sinceBurstStart: date.timeIntervalSince(burst.burstStart),
            sinceLastTap: date.timeIntervalSince(burst.lastTap))
    }
}
#endif

/// Records a control's frame in the "hud" space via a callback (skipping the geometry observer
/// completely when `onChange` is nil).
struct FrameAnchor<Key: Hashable>: ViewModifier {
    let key: Key
    let onChange: ((Key, CGRect) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onChange {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("hud")) } action: { onChange(key, $0) }
        } else {
            content
        }
    }
}

private extension View {
    func trackPresentation<MenuContent: View>(
        isPresented: Binding<Bool>,
        detents: Set<PresentationDetent> = [.medium, .large],
        @ViewBuilder menu: @escaping () -> MenuContent
    ) -> some View {
        modifier(TrackPresentation(isPresented: isPresented, detents: detents, menu: menu))
    }
}

#if DEBUG && !os(tvOS)
// Full player chrome over a black frame, in a live `.playing` state — the diagnostic
// asset the HUD-builder dedup is render-verified against (phone statics vs `u`-scaled big
// metrics). The `bigWidth` seam forces the iPad layout on the iPhone sim so both variants
// render on one destination. Non-tvOS only (the tvOS chrome has a different init surface
// and is verified headless).
private struct PlayerControlsPreviewHost: View {
    let bigWidth: CGFloat?
    var shelf: PlayerShelfTab? = nil
    var menu: PlayerTrackMenuKind? = nil
    @State private var vm = PlayerViewModel.previewPlaying()
    @State private var controls: PlayerTouchControls?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controls {
                PlayerControlsView(
                    vm: vm,
                    session: nil,
                    controls: controls,
                    pullDragging: false,
                    onDismiss: {},
                    previewBigWidth: bigWidth
                )
            }
        }
        .onAppear {
            let made = PlayerTouchControls.preview(for: vm)
            if let shelf { made.choose(shelf) }
            controls = made
        }
        .environment(\.colorScheme, .dark)
        // Opened once the chips are laid out, as a tap would.
        .task {
            guard let menu else { return }
            try? await Task.sleep(for: .seconds(1))
            controls?.open(menu)
        }
    }
}

#Preview("HUD — phone") { PlayerControlsPreviewHost(bigWidth: nil) }
#Preview("HUD — big (iPad)") { PlayerControlsPreviewHost(bigWidth: 1180) }
#Preview("HUD — big (iPad), Chapters open", traits: .fixedLayout(width: 1180, height: 820)) {
    PlayerControlsPreviewHost(bigWidth: 1180, shelf: .chapters)
}
#Preview("HUD — phone landscape, Speed menu open", traits: .fixedLayout(width: 852, height: 393)) {
    PlayerControlsPreviewHost(bigWidth: nil, menu: .speed)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, .compact)
}
#Preview("HUD — phone landscape, Chapters open", traits: .fixedLayout(width: 852, height: 393)) {
    PlayerControlsPreviewHost(bigWidth: nil, shelf: .chapters)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, .compact)
}

// iPhone render checks at the phone's true portrait (~393pt) and landscape (~852pt) widths,
// both with the iPhone-only rotate control in the top bar.
#Preview("HUD — phone portrait", traits: .fixedLayout(width: 393, height: 852)) {
    // `.fixedLayout` canvases don't derive a size class from their aspect, so inject the
    // ones the rotate button reads (iPhone portrait == compact × regular → offers landscape).
    PlayerControlsPreviewHost(bigWidth: nil)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, .regular)
}
#Preview("HUD — phone landscape", traits: .fixedLayout(width: 852, height: 393)) {
    // iPhone landscape == `.compact` → the rotate button offers portrait.
    PlayerControlsPreviewHost(bigWidth: nil)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, .compact)
}
#endif
