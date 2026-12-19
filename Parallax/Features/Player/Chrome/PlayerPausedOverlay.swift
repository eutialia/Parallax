import SwiftUI

/// tvOS paused-status layer: a dim wash plus a flat centered glyph. The glyph sits
/// exactly where iPad's play/pause disc sits and at the same glyph size — but bare,
/// translucent, disc-less and glass-less ON PURPOSE: it reports state, and anything
/// platter-shaped on tvOS reads as focusable. Never intercepts input; the remote's
/// play/pause works straight through it.
///
/// It owns its OWN appear/morph/close lifecycle off `isPaused`, so the parent mounts it
/// for the whole eligible window (floor playback, not scrubbing/stalling) rather than
/// toggling it on `!desiredPlaying`:
///   nothing → (pause) pause glyph scales in → held while paused →
///   (resume) glyph morphs to play, lingers → scrim closes.
/// A plain show/hide cut straight from "paused" to gone the instant playback resumed,
/// with no play-glyph beat.
struct PlayerPausedOverlay: View {
    let metrics: PlayerMetrics
    /// The floor brings the dim; `.fullHUD` already has the controls scrim, so the
    /// glyph rides alone there (stacked dims read as a brightness glitch).
    var dimmed: Bool = true
    /// Live pause intent (`!vm.desiredPlaying`): the user's transport intent, never the
    /// engine's lagging mirror. Drives the lifecycle below.
    let isPaused: Bool

    @State private var visible = false
    @State private var glyph = "pause.fill"
    @State private var closeTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How long the play glyph lingers after a resume before the scrim closes — long
    /// enough to read the morph, short enough to feel like an acknowledgement.
    private let resumeHold: Duration = .milliseconds(450)
    private let fade: Duration = .milliseconds(280)

    var body: some View {
        // Always mounted and driven by opacity, so a pause pressed while the glyph is closing
        // reverses it instead of drawing a second one over the first.
        ZStack {
            if dimmed {
                PlayerScrimStyle.dim(PlayerScrimStyle.pausedDim)
                    .opacity(visible ? 1 : 0)
            }
            Image(systemName: glyph)
                .font(.player(metrics.pausedGlyph, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
                .shadow(color: .black.opacity(0.35), radius: 10 * metrics.u, y: 2 * metrics.u)
                // pause.fill ⇄ play.fill morph the bars into the triangle in place.
                .contentTransition(.symbolEffect(.replace))
                .animation(.snappy(duration: 0.32), value: glyph)
                // Scale-in on appear / scale-out on close, distinct from the morph.
                // Reduce Motion keeps the fade and drops the scale.
                .scaleEffect(visible || reduceMotion ? 1 : 0.82)
                .opacity(visible ? 1 : 0)
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: fade / .seconds(1)), value: visible)
        .onChange(of: isPaused, initial: true) { _, paused in
            closeTask?.cancel()
            if paused {
                // Show (or morph back from a play glyph mid-close) and hold.
                glyph = "pause.fill"
                visible = true
            } else if visible {
                // Resume: morph the held pause glyph into play, linger, then close.
                glyph = "play.fill"
                closeTask = Task {
                    try? await Task.sleep(for: resumeHold)
                    guard !Task.isCancelled else { return }
                    visible = false
                    // Back to the pause glyph once the fade is over, so the next pause scales it
                    // in instead of morphing it out of the play glyph.
                    try? await Task.sleep(for: fade)
                    guard !Task.isCancelled else { return }
                    glyph = "pause.fill"
                }
            }
            // !paused && !visible (normal playback / first mount): stay hidden.
        }
        .onDisappear { closeTask?.cancel() }
    }
}

#Preview("Paused · floor (dimmed)") {
    ZStack {
        LinearGradient(colors: [.orange, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        PlayerPausedOverlay(metrics: .tv, isPaused: true)
    }
    .frame(width: 1280, height: 720)
    .environment(\.colorScheme, .dark)
}

#Preview("Paused · over HUD scrim (undimmed)") {
    ZStack {
        LinearGradient(colors: [.orange, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        PlayerPausedOverlay(metrics: .tv, dimmed: false, isPaused: true)
    }
    .frame(width: 1280, height: 720)
    .environment(\.colorScheme, .dark)
}
