import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// The contextual Skip Intro / Skip Recap / Next Episode button — a Netflix-style
/// overlay anchored bottom-trailing, just above where the scrubber's remaining-time
/// label sits, so it reads correctly whether the HUD is up or the screen is clean.
///
/// It is INDEPENDENT of the auto-hide HUD: driven purely by which segment the
/// playhead is inside (`vm.segmentPrompt`), it appears over a clean frame on segment
/// entry and runs a reverse-fill countdown, then auto-hides. **One-shot**: once it
/// expires (or is dismissed) it stays suppressed for that segment until the playhead
/// leaves and re-enters — `vm.segmentPromptGate`, which the tvOS remote pipeline shares.
///
/// - iOS: a tappable glass capsule. Tap fires the action; the surrounding screen-tap
///   layer still toggles the HUD.
/// - tvOS: a VISUAL affordance only. The floor's `TVRemoteInputView` already holds
///   focus, so `PlayerRemoteControls.send` reinterprets floor presses while this shows — Select
///   fires the action, any directional press reveals the HUD (and one-shot-dismisses
///   this). No competing focusable, so the focus engine never strands.
struct PlayerSegmentPrompt: View {
    let vm: PlayerViewModel
    /// Whether the button may show at all right now. tvOS passes `hudState == .floor`
    /// (revealing the HUD hides it); iOS passes `PlayerTouchChrome.segmentPromptEnabled`
    /// (the collapsed drag-scrub bar reads as a clean screen and owns the bottom edge).
    let enabled: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drain: Double = 1

    private var gate: SegmentPromptGate { vm.segmentPromptGate }
    /// The identity the countdown + visibility callbacks key on: the shown segment, or
    /// nil when nothing should show. A new value re-arms the timer and the drain.
    private var shownKey: String? { gate.shownSegmentID(enabled: enabled) }
    private var visible: Bool { shownKey != nil }

    private static func icon(_ button: SegmentButton) -> String {
        button.isNextEpisode ? "forward.end.fill" : "forward.fill"
    }

    var body: some View {
        // Respects safe area identically to `PlayerControlsView.bottomStack`, so the prompt
        // aligns to `padX` on landscape iPhone / Apple TV and always clears the chips below.
        // Metrics still derive from the physical window size so status-bar toggles never resize it.
        GeometryReader { geo in
            let physical = CGSize(
                width: geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing,
                height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
            )
            let m = PlayerMetrics.forSurface(physical)
            ZStack(alignment: .bottomTrailing) {
                // Inert — only the button hit-tests, so empty taps still reach the
                // screen-tap-to-toggle layer beneath the chrome.
                Color.clear.allowsHitTesting(false)
                if visible, let button = vm.segmentButton {
                    control(button, m)
                        .padding(.trailing, trailingInset(m))
                        .padding(.bottom, bottomInset(m))
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .animation(.playerStateCrossfade, value: visible)
        // Arm/disarm: a new shown segment resets the drain and (re)starts it; clearing
        // resets so the next segment opens full.
        .onChange(of: shownKey, initial: true) { _, key in
            drain = 1
            if key != nil, !reduceMotion {
                withAnimation(.linear(duration: SegmentPromptGate.countdown / .seconds(1))) { drain = 0 }
            }
        }
        // Keyed on the shown segment, so the countdown cancels the moment the button hides
        // or the segment changes.
        .task(id: shownKey) {
            guard shownKey != nil else { return }
            await gate.runCountdown()
        }
    }

    @ViewBuilder
    private func control(_ prompt: SegmentButton, _ m: PlayerMetrics) -> some View {
        let button = SegmentPromptButton(icon: Self.icon(prompt), label: prompt.title, sub: prompt.subtitle,
                                         drain: drain, metrics: m)
        #if os(tvOS)
        // Visual only for sighted users — the floor remote drives it through `PlayerRemoteControls`
        // — but VoiceOver needs a labeled, activatable element or the Skip Intro / Next Episode
        // affordance is invisible to it. The action mirrors the iOS tap.
        button
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(prompt.accessibilityLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { vm.activateSegmentPrompt() }
        #else
        let hitSlop = max(0, (PlayerMetrics.tapTarget - SegmentPromptButton.height(for: m)) / 2)
        Button(action: vm.activateSegmentPrompt) {
            button
                // Lift a prompt drawn under the 44pt HIG tap minimum without growing the capsule.
                .padding(.vertical, hitSlop)
                .contentShape(.rect)
                .padding(.vertical, -hitSlop)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(prompt.accessibilityLabel)
        #endif
    }

    // MARK: Placement — pinned above the chips' row.

    private func trailingInset(_ m: PlayerMetrics) -> CGFloat {
        m.padX
    }
    private func bottomInset(_ m: PlayerMetrics) -> CGFloat {
        m.segmentPromptBottom
    }
}

/// The pure visual: a white capsule with ink content — the hero Play/Resume pill's
/// vocabulary (`PrimaryPlayButton`), for contrast over the always-dark player — and a
/// reverse-fill countdown wash that drains its width to zero over the prompt's
/// lifetime. Stateless, so the `#Preview` can exercise the chrome and the drain at any
/// fraction without a live view model.
private struct SegmentPromptButton: View {
    let icon: String
    let label: String
    /// Secondary line — the next episode's name (the "Up Next" content). Dimmed and
    /// width-capped so a long title can't blow the capsule out; overflow loops.
    var sub: String? = nil
    /// 1 = full (just appeared) … 0 = empty (about to hide). Drives the infill width.
    let drain: Double
    let metrics: PlayerMetrics

    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: iconGap) {
            Image(systemName: icon)
                .font(.player(iconSize, weight: .semibold))
            Text(label)
                .font(.player(fontSize, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)   // never clip the CTA
            if let sub {
                // Fills the fixed pill's remaining width; a title that overflows it
                // loops (marquee) instead of stretching the capsule. Loops without
                // focus: on tvOS this capsule is a visual-only, non-focusable overlay.
                // Faster than the menu-row defaults: the prompt lives 5s, so the
                // default 1.5s delay at 30pt/s could never reach a long title's
                // tail before the auto-hide.
                MarqueeText(
                    text: sub,
                    font: .player(fontSize, weight: .semibold),
                    color: Color.playerInk.opacity(0.6),
                    loopsWithoutFocus: true,
                    startDelay: 0.75,
                    pointsPerSecond: 45
                )
            }
        }
        // One fixed width for every prompt, so Skip Intro and Next Episode read as
        // the same control: skip prompts center their short content, Next Episode
        // fills the row with the rolling title.
        .frame(maxWidth: .infinity, alignment: sub == nil ? .center : .leading)
        .foregroundStyle(Color.playerInk)
        .frame(height: height)
        .padding(.horizontal, padX)
        .frame(width: width)
        // The reverse-fill countdown: an ink wash over the white face, its width
        // scaled by the remaining time. Behind the label, above the fill; the outer
        // clip rounds it to the capsule.
        .background(alignment: .leading) {
            Rectangle()
                .fill(Color.playerInk.opacity(0.12))
                .scaleEffect(x: max(0, min(1, drain)), anchor: .leading)
        }
        // The hero Play/Resume vocabulary (PrimaryPlayButton): a white face + ink
        // label in both themes — high contrast over the always-dark player. iOS rides
        // white-tinted interactive glass pinned dark; tvOS keeps the flat white fill
        // (never focused here — the floor remote drives this pill).
        #if os(tvOS)
        // Unlike the hero pill, nothing else carries visibility here — no focus
        // platter, no `tvChipButton()` lift/shadow — so a soft ink hairline keeps
        // the capsule's silhouette when the video behind it is near-white.
        .flatControlFill(focused: false, rest: .white, hairline: .black.opacity(0.15), in: shape)
        #else
        .glassEffect(.regular.tint(.white).interactive(), in: shape)
        .environment(\.colorScheme, .dark)
        #endif
        .clipShape(shape)
        .contentShape(shape)
    }

    static func height(for metrics: PlayerMetrics) -> CGFloat {
        metrics.deviceClass == .phone ? PlayerMetrics.phoneCloseSize : metrics.chipHeight
    }

    private var height: CGFloat { Self.height(for: metrics) }
    private var fontSize: CGFloat { metrics.deviceClass == .phone ? 15 : metrics.chipFontSize }
    private var iconSize: CGFloat { metrics.deviceClass == .phone ? 15 : metrics.chipIconSize }
    private var padX: CGFloat { metrics.deviceClass == .phone ? 16 : metrics.chipPadX }
    private var iconGap: CGFloat { metrics.deviceClass == .phone ? 8 : 10 * metrics.u }
    /// The shared fixed pill width — one size for Skip Intro and Next Episode, sized
    /// between "Skip Intro looks stranded" and "the episode title has no room": on
    /// phone it stays well inside a portrait viewport (the old content-driven pill
    /// could span nearly all of it); big screens balance against the ~200pt-natural
    /// skip pill. Titles that overflow the leftover slot roll to reveal more within
    /// the prompt's 5s life (see the tuned `MarqueeText` speed above).
    private var width: CGFloat { metrics.deviceClass == .phone ? 280 : 460 * metrics.u }
}

#Preview("Segment prompts", traits: .fixedLayout(width: 1000, height: 620)) {
    ZStack {
        LinearGradient(colors: [.indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        VStack(spacing: 40) {
            SegmentPromptButton(icon: "forward.fill", label: "Skip Intro", drain: 1.0, metrics: .tv)
            SegmentPromptButton(icon: "forward.fill", label: "Skip Recap", drain: 0.55, metrics: .tv)
            SegmentPromptButton(icon: "forward.end.fill", label: "Next Episode",
                                sub: "The Rains of Castamere", drain: 0.35, metrics: .tv)
            SegmentPromptButton(icon: "forward.end.fill", label: "Next Episode",
                                sub: "A Very Long Episode Title That Has To Roll", drain: 0.2, metrics: .tv)
        }
    }
    .frame(width: 1000, height: 620)
    .environment(\.colorScheme, .dark)
    // Snapshot-stable truncation branch (see `marqueeEnabled`).
    .environment(\.marqueeEnabled, false)
}

#Preview("Segment prompts (phone)", traits: .fixedLayout(width: 420, height: 420)) {
    ZStack {
        LinearGradient(colors: [.indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        VStack(spacing: 24) {
            SegmentPromptButton(icon: "forward.fill", label: "Skip Intro", drain: 1.0, metrics: .phone)
            SegmentPromptButton(icon: "forward.end.fill", label: "Next Episode",
                                sub: "Ozymandias", drain: 0.6, metrics: .phone)
            SegmentPromptButton(icon: "forward.end.fill", label: "Next Episode",
                                sub: "The Rains of Castamere", drain: 0.35, metrics: .phone)
        }
    }
    .frame(width: 420, height: 420)
    .environment(\.colorScheme, .dark)
    // Snapshot-stable truncation branch (see `marqueeEnabled`).
    .environment(\.marqueeEnabled, false)
}

// Marquee left ON: the loop never quiesces, so this is for the live canvas only —
// `RenderPreview` would time out on it (see `marqueeEnabled`).
#Preview("Segment prompt · live marquee (canvas only)", traits: .fixedLayout(width: 1000, height: 300)) {
    ZStack {
        LinearGradient(colors: [.indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        SegmentPromptButton(icon: "forward.end.fill", label: "Next Episode",
                            sub: "A Very Long Episode Title That Has To Roll", drain: 0.5, metrics: .tv)
    }
    .frame(width: 1000, height: 300)
    .environment(\.colorScheme, .dark)
}
