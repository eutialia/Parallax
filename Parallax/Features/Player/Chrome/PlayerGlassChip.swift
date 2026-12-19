import SwiftUI

/// Pill control for the chips above the bar and the tabs under it: a capsule when it reads words,
/// a circle when it shows only its symbol. Liquid Glass off-state with
/// a white hairline; solid-white on-state with dark ink label (the active/menu-open
/// look). All sizes scale via `metrics`. `tvChipButton()` supplies the tvOS focus lift
/// (no system platter) and `.plain` on iOS.
struct PlayerGlassChip: View {
    let systemImage: String?
    let label: String?
    var sub: String? = nil
    /// After the words: the chevron of a chip that opens a menu and reads its current choice.
    var trailingSystemImage: String? = nil
    var isActive: Bool = false
    /// The active look lands at once on touch. A tab's shelf swaps its cards at once, and a
    /// mark fading in behind them reads as lag.
    var marksAtOnce: Bool = false
    /// The chip has vacated its spot for the inline track panel (iOS): content goes
    /// transparent AND the glass flips to `.identity`, which removes the material at
    /// the source — a bare `.opacity(0)` leaves the capsule visible whenever a
    /// `GlassEffectContainer` is rendering member glass in its own layer (the tvOS
    /// focus-ghost class of bug; the chip row's container is gone, but identity
    /// keeps this correct regardless of future containment).
    var isVacated: Bool = false
    /// Work the chip already committed to is still in flight (a sidecar subtitle being
    /// fetched — a cold embedded Jellyfin stream is extracted server-side and can take
    /// seconds). The glyph slot spins, the label keeps naming the TARGET, and the button
    /// stays live: picking a different track from the menu cancels the pending fetch.
    var isLoading: Bool = false
    /// Bumps when that work failed: the glyph wiggles once as it comes back from the spinner.
    var failureTick: Int = 0
    let metrics: PlayerMetrics
    let accessibilityLabel: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        #if os(tvOS)
        // tvOS: glass INSIDE the button — the platter follows focus, which only the
        // reader inside the label can see.
        Button(action: action) {
            TVFocusReader { focused in
                chrome(chipLabel(platter: focused), platter: focused)
            }
        }
        .tvChipButton()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(loadingTraits)
        #else
        // iOS: glass OUTSIDE the button (the split pill's architecture). Bisect
        // renders proved `.interactive()` glass inside a Button paints an armed,
        // brighter standing sheen — the "super glass" chips next to the subtle
        // pill. No focus engine here, so the platter is purely `isActive`, which
        // is known without the reader.
        chrome(
            Button(action: action) {
                chipLabel(platter: isActive)
                    // Lift a chip drawn under the 44pt HIG tap minimum WITHOUT growing the glass:
                    // pad out (both axes for symbol-only circles, vertically for wide capsules),
                    // hit-test the padded rect, then reclaim the layout size with negative padding.
                    .padding(.vertical, iOSVerticalHitSlop)
                    .padding(.horizontal, iOSHorizontalHitSlop)
                    .contentShape(.rect)
                    .padding(.vertical, -iOSVerticalHitSlop)
                    .padding(.horizontal, -iOSHorizontalHitSlop)
            }
            .tvChipButton(),
            platter: isActive
        )
        .contentShape(.hoverEffect, Capsule())
        .hoverEffect(.highlight)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(loadingTraits)
        #endif
    }

    private var loadingTraits: AccessibilityTraits { isLoading ? .updatesFrequently : [] }

    #if !os(tvOS)
    /// Transparent vertical padding that lifts the chip's tap target to the 44pt HIG minimum
    /// without resizing the glass capsule. 0 once the chip is already ≥44pt.
    private var iOSVerticalHitSlop: CGFloat { max(0, (PlayerMetrics.tapTarget - metrics.chipHeight) / 2) }
    /// Symbol-only circle chips are only `chipHeight` wide, so they need horizontal padding too
    /// to clear the 44pt HIG tap width.
    private var iOSHorizontalHitSlop: CGFloat { label == nil ? iOSVerticalHitSlop : 0 }
    #endif

    /// tvOS shows the active chip on a frosted tinted-glass base (the platter is focus's);
    /// iOS has no focus engine, so active IS the platter and the tint base never applies.
    /// A computed property (not a `let false` in `content`) so the iOS compiler doesn't
    /// constant-fold the border ternary into a "will never be executed" warning.
    private var usesActiveTintBase: Bool {
        #if os(tvOS)
        isActive
        #else
        false
        #endif
    }

    // tvOS HIG focus contract: the FOCUSED chip owns the solid-white-platter + ink
    // look, so the active state must not reuse it (a white "active" chip reads as
    // focused and made selection ambiguous on Apple TV). Active-but-unfocused gets a
    // brighter tinted glass instead. iOS has no focus engine, so active keeps the
    // solid look there — white means "this menu is open", nothing competes with it.
    //
    // The platter is a fading layer OVER an always-mounted glass base, never an
    // `if platter` branch: a structural swap fires any enclosing glass container's
    // matchedGeometry morph and snaps with no crossfade. Only the active/rest glass
    // split stays structural — that flips on click, not focus.
    private func chipLabel(platter: Bool) -> some View {
        let fg: Color = platter ? .playerInk : .white
        return HStack(spacing: metrics.chipGap) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.player(metrics.chipIconSize, weight: .semibold))
                    .symbolEffect(.wiggle, value: failureTick)
                    .opacity(isLoading ? 0 : 1)
                    // The spinner rides in an OVERLAY, so it contributes no width: the chip
                    // measures the same loading or not and the row can't shift under a fetch.
                    // Always mounted and crossfaded for the platter's reason — a structural
                    // swap inside the glass container snaps instead of fading.
                    .overlay {
                        ProgressView()
                            .controlSize(metrics.chipSpinnerSize)
                            .tint(fg)
                            .opacity(isLoading ? 1 : 0)
                    }
                    .animation(.playerStateCrossfade, value: isLoading)
            }
            if let label {
                Text(label)
                    .font(.player(metrics.chipFontSize, weight: .semibold))
                    .lineLimit(1)
                if let sub {
                    Text(sub)
                        .font(.player(metrics.chipFontSize, weight: .semibold))
                        .foregroundStyle(fg.opacity(0.6))
                        .lineLimit(1)
                }
            }
            if let trailingSystemImage {
                Image(systemName: trailingSystemImage)
                    .font(.player(metrics.chipFontSize * 0.7, weight: .bold))
            }
        }
        .foregroundStyle(fg)
        .frame(minWidth: label == nil ? metrics.chipHeight : nil, minHeight: metrics.chipHeight, maxHeight: metrics.chipHeight)
        .padding(.horizontal, label == nil ? 0 : metrics.chipPadX)
        .background(Capsule().fill(.white.opacity(0.93)).opacity(platter ? 1 : 0))
    }

    /// On tvOS the platter is focus and always fades; on touch it is `isActive`.
    private func platterAnimation(_ platter: Bool) -> Animation? {
        #if os(tvOS)
        .tvFocusChrome(platter)
        #else
        marksAtOnce ? nil : .chromeToggle
        #endif
    }

    /// The capsule's material: glass + dim + hairline, with the platter/vacated
    /// states flipping the glass to `.identity` so its material (edge rim + outward
    /// shadow, which opaque white can't cover) vanishes.
    @ViewBuilder
    private func chrome(_ content: some View, platter: Bool) -> some View {
        let activeTint = usesActiveTintBase
        let glassOff = platter || isVacated
        Group {
            if activeTint {
                content.glassEffect(
                    glassOff ? .identity : .regular.tint(.white.opacity(0.22)).interactive(isEnabled),
                    in: Capsule()
                )
            } else {
                // The shared over-video recipe, minus its hairline (the chip's rim is
                // stateful, below). The material ramp is rest = clear glass · active =
                // frosted tinted glass · focused = platter.
                content.playerGlassSurface(in: Capsule(), off: glassOff, hairline: nil)
            }
        }
        .overlay {
            Capsule().strokeBorder(
                .white.opacity(isVacated ? 0 : platter ? 0.5 : activeTint ? 0.45 : 0.20), lineWidth: 1)
        }
        // The chip clears out ahead of its panel and comes back as the panel lands, so the
        // two are never both on screen.
        .animation(isVacated ? .easeOut(duration: 0.1) : .easeOut(duration: 0.16).delay(0.08)) {
            $0.opacity(isVacated ? 0 : 1)
        }
        // The vacated chip is invisible but its Button isn't gone: without these the
        // tap survives by ZStack-ordering luck alone, and VoiceOver (which ignores
        // hit order) can still focus and re-fire the hidden chip under its panel.
        .allowsHitTesting(!isVacated)
        .accessibilityHidden(isVacated)
        #if os(tvOS)
        .contentShape(Capsule())
        #endif
        .animation(platterAnimation(platter), value: platter)
    }
}

// The real iPhone bottom row at its compact `.phone` scale, over a dark wash so the
// glass reads — checks the chip set doesn't crowd horizontally and the pill height matches
// `PlayerMetrics.phoneChipHeight` (34pt). `.fixedLayout` pins the canvas to an
// iPhone-landscape-width slice so it renders without a portrait device frame.
//
// The two subtitle chips are the width-parity check: identical labels, one resting and
// one mid-fetch. Their capsules must measure the same, and the chips after them must
// start at the same x — a spinner that grew the glyph slot shows up as a shove right.
#Preview("iPhone chip row", traits: .fixedLayout(width: 852, height: 150)) {
    ZStack {
        LinearGradient(colors: [.black.opacity(0.2), .black], startPoint: .top, endPoint: .bottom)
        HStack(spacing: PlayerMetrics.phoneChipRowGap) {
            PlayerGlassChip(systemImage: "waveform", label: "Japanese", sub: "5.1",
                            metrics: .phone, accessibilityLabel: "Audio") {}
            PlayerGlassChip(systemImage: "captions.bubble", label: "Chinese (Simplified)",
                            metrics: .phone, accessibilityLabel: "Subtitles") {}
            PlayerGlassChip(systemImage: "captions.bubble", label: "Chinese (Simplified)",
                            isLoading: true, metrics: .phone, accessibilityLabel: "Subtitles") {}
            PlayerGlassChip(systemImage: "timer", label: nil,
                            metrics: .phone, accessibilityLabel: "Speed") {}
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PlayerMetrics.phonePadX)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, PlayerMetrics.phone.chipsBottom)
    }
    .environment(\.colorScheme, .dark)
}

// Same width-parity pair as the phone row, at the 10-foot scale where the spinner is
// `.regular` instead of `.small`: the two "French" chips must be the same width.
#Preview("Track chips · tv", traits: .fixedLayout(width: 1180, height: 220)) {
    ZStack {
        LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom)
        HStack(spacing: 14) {
            PlayerGlassChip(systemImage: "waveform", label: "English", sub: "5.1",
                            metrics: .tv, accessibilityLabel: "Audio") {}
            PlayerGlassChip(systemImage: "captions.bubble", label: "French",
                            metrics: .tv, accessibilityLabel: "Subtitles") {}
            PlayerGlassChip(systemImage: "captions.bubble", label: "French",
                            isLoading: true, metrics: .tv, accessibilityLabel: "Subtitles") {}
            PlayerGlassChip(systemImage: "timer", label: "1.0×",
                            isActive: true, metrics: .tv, accessibilityLabel: "Speed") {}
        }
    }
    .environment(\.colorScheme, .dark)
}
