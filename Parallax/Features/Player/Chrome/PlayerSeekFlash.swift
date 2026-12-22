import SwiftUI
import ParallaxFeatures

/// Double-tap seek affordance (the design's YouTube vocabulary): a radial dome
/// darkens the tapped side while three chevrons march in the seek direction over
/// an accumulating "N seconds" label, and a ripple blooms from the tap point.
/// No full-surface dim — the gesture is the affordance, so the picture stays the
/// subject. Purely visual (hit testing off): the owner mounts one per burst and
/// bumps `trigger` on every repeat tap. Repeat taps EXTEND the flash, they don't
/// restart it — the dome holds and the chevrons keep looping (the prototype's
/// infinite march) while only the ripple re-blooms per tap; the fade-out runs
/// `SeekFlashMotion.duration` after the last tap, when the owner clears the state.
///
/// The HUD's bar rides the bottom alone during a double-tap burst, at its own spot, faded on
/// this dome's `SeekFlashMotion.envelope`, so the two show and hide together.
///
/// App target only: pure SwiftUI, no platform conditionals (the double-tap gesture
/// driving it is wired by the touch platforms; tvOS seeks through its HUD reducer).
struct PlayerSeekFlash: View {

    var direction: PlayerSeekDirection
    /// The running burst's accumulated skip, as `PlayerSeekBurst` words it.
    var label: String
    var accessibilityLabel: String
    /// Tap location in the player surface's coordinate space — the ripple's origin.
    var tapPoint: CGPoint
    /// Bumped by the owner on every tap of the burst — re-arms the ripple and
    /// pushes the fade-out back; the march loop is never reset.
    var trigger: Int
    var metrics: PlayerMetrics
    /// Diagnostic/preview hook: freezes the flash at a fixed progress (0…1) of a
    /// single-tap timeline. Never set in production.
    var frozenProgress: Double? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// First tap of the burst — anchors the rise and the looping march.
    @State private var burstStart = Date.now
    /// Latest tap — anchors the ripple bloom and the fade-out.
    @State private var lastTap = Date.now

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(paused: reduceMotion || frozenProgress != nil)) { context in
                flash(at: context.date, in: geo.size)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: trigger) { lastTap = .now }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    /// Seconds since the burst began — the rise + march clock.
    private func sinceBurstStart(at date: Date) -> TimeInterval {
        if let frozenProgress { return frozenProgress * SeekFlashMotion.duration }
        // Reduce Motion: a single held frame at the flash's peak (no march/ripple);
        // the owner's timed clear still dismisses it.
        if reduceMotion { return SeekFlashMotion.held }
        return max(date.timeIntervalSince(burstStart), 0)
    }

    /// Seconds since the latest tap — the ripple + fade-out clock.
    private func sinceLastTap(at date: Date) -> TimeInterval {
        if let frozenProgress { return frozenProgress * SeekFlashMotion.duration }
        if reduceMotion { return SeekFlashMotion.held }
        return max(date.timeIntervalSince(lastTap), 0)
    }

    private func flash(at date: Date, in size: CGSize) -> some View {
        let sinceStart = sinceBurstStart(at: date)
        let sinceLast = sinceLastTap(at: date)
        let forward = direction == .forward
        let domeWidth = size.width * SeekDome.width
        let domeHeight = size.height * SeekDome.height
        let domeCenterX = forward ? size.width - domeWidth / 2 : domeWidth / 2
        let fade = SeekFlashMotion.envelope(sinceBurstStart: sinceStart, sinceLastTap: sinceLast)

        return ZStack {
            dome(forward: forward, width: domeWidth, height: domeHeight)
                .position(x: domeCenterX, y: size.height / 2)
                .opacity(fade)

            if !reduceMotion {
                let ripple = min(sinceLast / SeekFlashMotion.duration, 1)
                Circle()
                    .fill(Color.onArt)
                    .frame(width: metrics.seekRippleSize, height: metrics.seekRippleSize)
                    .scaleEffect(SeekFlashMotion.rippleScale(ripple))
                    .opacity(SeekFlashMotion.rippleOpacity(ripple))
                    .position(tapPoint)
            }

            seekContent(sinceStart: sinceStart, forward: forward)
                .position(x: domeCenterX, y: size.height / 2)
                .opacity(fade)
        }
        .frame(width: size.width, height: size.height)
    }

    /// An elliptical darkening centred toward the outer edge. It fades to clear just past the
    /// dome's inner edge, which is what forms the dome shape — no clip needed.
    private func dome(forward: Bool, width: CGFloat, height: CGFloat) -> some View {
        EllipticalGradient(gradient: .seekDome)
            .frame(width: width * SeekDome.ellipse.width, height: height * SeekDome.ellipse.height)
            .position(x: width * (forward ? SeekDome.middle : 1 - SeekDome.middle), y: height / 2)
            .frame(width: width, height: height)
    }

    private func seekContent(sinceStart: TimeInterval, forward: Bool) -> some View {
        VStack(spacing: metrics.seekContentGap) {
            HStack(spacing: metrics.seekChevronGap) {
                ForEach(0..<SeekDome.chevrons, id: \.self) { slot in
                    // March order leads in the seek direction: left→right forward,
                    // right→left backward.
                    let order = forward ? slot : SeekDome.chevrons - 1 - slot
                    let pulse = reduceMotion ? 1.0 : SeekFlashMotion.chevronPulse(sinceStart: sinceStart, order: order)
                    Image(systemName: forward ? "chevron.right" : "chevron.left")
                        .font(metrics.seekChevronFont)
                        .foregroundStyle(Color.onArt)
                        .opacity(Dim.chevron + (1 - Dim.chevron) * pulse)
                        .scaleEffect(Scale.entering + (1 - Scale.entering) * pulse)
                        .dropShadow(.playerMark(metrics.u))
                }
            }
            Text(label)
                .font(metrics.clockFont)
                .foregroundStyle(Color.onArt)
                .dropShadow(.playerMark(metrics.u))
        }
    }
}

#Preview("Seek forward / back") {
    // A mid-grey "video" bed — bright enough to judge the dome's darkening, which
    // vanishes on a near-black background.
    let bed = LinearGradient(colors: [Color(white: 0.45), Color(white: 0.25)],
                             startPoint: .topLeading, endPoint: .bottomTrailing)
    VStack(spacing: 1) {
        ZStack {
            bed
            PlayerSeekFlash(direction: .forward, label: "20 seconds", accessibilityLabel: "Skipped forward 20 seconds",
                            tapPoint: CGPoint(x: 1280 * 0.84, y: 360 * 0.55),
                            trigger: 0, metrics: PlayerMetrics(width: 1280),
                            frozenProgress: 0.3)
        }
        .frame(width: 1280, height: 360)
        ZStack {
            bed
            PlayerSeekFlash(direction: .backward, label: "10 seconds", accessibilityLabel: "Skipped back 10 seconds",
                            tapPoint: CGPoint(x: 1280 * 0.16, y: 360 * 0.45),
                            trigger: 0, metrics: PlayerMetrics(width: 1280),
                            frozenProgress: 0.7)
        }
        .frame(width: 1280, height: 360)
    }
}
