import SwiftUI
import ParallaxFeatures

#if os(tvOS)
/// Isolated tvOS scrubber subview so playback ticks (`vm.currentPosition`, `vm.bufferedTo`,
/// `vm.virtualFraction`, `vm.seekSpan`, `vm.scrubPreview`) only update the progress bar and never
/// invalidate `PlayerControlsView.body`.
struct LiveTVPlayerScrubber: View {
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
                              scrubDigitRoll: .playerStep)
        }
        .buttonStyle(TVQuietButtonStyle())
        .disabled(!controls.state.chromeUp || controls.shelfOwnsScreen)
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text(positionValue))
        .focused(scrubberFocused)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("hud")) } action: { onScrubberFrame($0) }
        .onChange(of: fraction, initial: true) { _, newValue in onFractionChanged(newValue) }
        .animation(.chromeToggle, value: scrubberFocused.wrappedValue)
        .animation(.stateCrossfade, value: showsBubble)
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
struct LiveTouchPlayerScrubber: View {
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
            try? await Task.sleep(for: PlayerWait.hiddenBar)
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
                scrubDigitRoll: bursting ? .playerStep : nil,
                onScrubChanged: { controls.scrubDragged(to: $0) },
                onScrubEnded: { controls.scrubEnded(at: $0) },
                reportsPullExclusion: controlsVisible,
                suspendPullExclusion: pullDragging
            )
            .animation(.stateCrossfade, value: barScrubbing)
            .animation(bursting ? .playerStep : nil, value: vm.virtualFraction)
            .onAppear { vm.previewTargetPixelHeight = Int(ceil(metrics.scrubPreviewHeight * displayScale)) }
            .onChange(of: displayScale) { _, scale in
                vm.previewTargetPixelHeight = Int(ceil(metrics.scrubPreviewHeight * scale))
            }
            // Inside the element: an element at opacity 0 leaves the accessibility tree.
            .opacity(barOpacity(burst: burst, at: context.date))
            .accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue(Text(positionValue))
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityAdjustableAction { direction in
                controls.adjustScrubBar(direction == .increment ? .forward : .backward)
            }
            .padding(.horizontal, metrics.scrubberInsetX)
        }
    }

    private func barOpacity(burst: PlayerSeekBurst?, at date: Date) -> Double {
        if controlsVisible { return 1 }
        guard let burst else { return 0 }
        return reduceMotion ? 1 : SeekFlashMotion.envelope(
            sinceBurstStart: date.timeIntervalSince(burst.burstStart),
            sinceLastTap: date.timeIntervalSince(burst.lastTap))
    }
}
#endif
