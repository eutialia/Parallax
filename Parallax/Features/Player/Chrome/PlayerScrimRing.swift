import SwiftUI

/// The player's one loading primitive: a Material/YouTube-style white indeterminate
/// ring — a faint full-circle track under a bright arc that grows and shrinks while
/// the whole ring spins. Replaces the liquid-glass orb. The native circular
/// `ProgressView` is deliberately not used: it renders the spoked activity-indicator
/// style, not the clean ring the design specifies.
///
/// App target only: pure SwiftUI, no platform conditionals.
struct PlayerScrimRing: View {
    /// Outer diameter.
    var size: CGFloat
    /// Stroke width of both the track and the arc.
    var stroke: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            // Reduce Motion: the same composition at rest — a static quarter arc.
            let sweep = reduceMotion ? LoadingArc.restingSweep : LoadingArc.sweep(t)
            let rotation = reduceMotion ? LoadingArc.restingTurn : .degrees(LoadingArc.rotation(t))
            ZStack {
                ring.stroke(Color.playerTrack, lineWidth: stroke)
                ring.trim(from: 0, to: sweep)
                    .stroke(Color.onArt, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .rotationEffect(rotation)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)   // the owning scrim labels the whole state
    }

    /// Inset so the centred stroke stays inside the frame.
    private var ring: some InsettableShape { Circle().inset(by: stroke / 2) }
}

// The shipped sizes, derived from the live metrics so this can't go stale: the
// ring traces the centre play/pause disc (`scrimRing == transportPlay` — see
// PlayerMetrics), one geometry per device class.
#Preview("Ring sizes") {
    ZStack {
        Color.black.ignoresSafeArea()
        HStack(spacing: 48) {
            PlayerScrimRing(size: PlayerMetrics.tv.scrimRing,
                            stroke: PlayerMetrics.tv.scrimRingStroke)      // tvOS (u = 1)
            PlayerScrimRing(size: PlayerMetrics(width: 1366).scrimRing,
                            stroke: PlayerMetrics(width: 1366).scrimRingStroke)  // iPad
            PlayerScrimRing(size: PlayerMetrics.phone.scrimRing,
                            stroke: PlayerMetrics.phone.scrimRingStroke)   // iPhone
        }
    }
}
