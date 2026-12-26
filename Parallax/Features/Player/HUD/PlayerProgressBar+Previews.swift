#if DEBUG
import SwiftUI
import ParallaxFeatures

/// One diagnostic bar for the concrete/virtual previews below. Defaults are the settled
/// single-indicator bar in the monochrome fallback; each preview row overrides only the part
/// it is exhibiting. The flight id is arbitrary here — a render has no second flight to
/// supersede this one.
private func indicatorPreviewBar(
    played: Double,
    concrete: Double? = nil,
    delta: SeekDelta? = nil,
    mode: PlayerProgressBar.Mode = .normal,
    playhead: PlayerProgressBar.Playhead = .dot,
    bubble: String? = nil
) -> some View {
    PlayerProgressBar(metrics: .tv, mode: mode, playhead: playhead, played: played,
                      concrete: concrete, buffered: 0.81,
                      flight: delta.map { SeekSpan(id: 1, delta: $0) },
                      elapsed: "1:04:18", remaining: "-1:02:42",
                      elapsedSeconds: 3858, remainingSeconds: 3762,
                      chapters: [0.12, 0.41, 0.58, 0.89],
                      bubble: bubble.map { ScrubBubble(time: $0) })
}

/// The three accents every state preview is rendered against. Two artwork-plausible hues that
/// the normalizer would actually produce (`ArtworkAccent.normalized` clamps into
/// saturation 0.35–0.75, brightness ≥ 0.70) plus the white fallback a grey poster falls back to
/// — so a render answers "does the hue read" and "is the fallback still the monochrome bar" at
/// the same time. Both sit near the saturated end: that is where most posters now land, and a
/// hue that survives there survives anywhere in the band.
private enum ScrubAccentPreview {
    /// A warm poster's hue — the amber end of the range.
    static let ember = Color(hue: 0.06, saturation: 0.70, brightness: 0.92)
    /// A cool one — the teal/cyan end.
    static let cool = Color(hue: 0.55, saturation: 0.64, brightness: 0.86)
    /// No usable colour in the artwork: the bar is exactly what it was before the accent existed.
    static let fallback = Color.white

    static let all: [(String, Color)] = [("ember", ember), ("cool", cool), ("white", fallback)]
}

// PHASE 1 — the drag. Two indicators: the CONCRETE one (solid, on the paused playback
// position, carrying the played fill) and its VIRTUAL ghost riding the gesture. The gap
// between them carries the soft split band; the bubble belongs to the ghost.
//
// Row 1 — forward drag on the full-HUD bar: solid dot at 0.28, ghost dot at 0.72, band
//   LIFTED (it lies past the fill, on bare track).
// Row 2 — backward drag on the same bar: ghost at 0.28, solid at 0.72, band INKED (it lies
//   inside the fill). The fill must still end at 0.72 — honest to the concrete position.
// Row 3/4 — the same two on the mini bar, where the grammar is the vertical line.
#Preview("scrub indicators — drag (dot bar / line bar)", traits: .fixedLayout(width: 1200, height: 760)) {
    ZStack {
        LinearGradient(colors: [.purple, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        VStack(spacing: 70) {
            indicatorPreviewBar(played: 0.72, concrete: 0.28, mode: .scrub, bubble: "1:31:10")
            indicatorPreviewBar(played: 0.28, concrete: 0.72, mode: .scrub, bubble: "0:35:20")
            indicatorPreviewBar(played: 0.72, concrete: 0.28, mode: .scrub,
                                playhead: .line, bubble: "1:31:10")
            indicatorPreviewBar(played: 0.28, concrete: 0.72, mode: .scrub,
                                playhead: .line, bubble: "0:35:20")
        }
        .padding(60)
        .environment(\.seekPulsePreview, .dragging)
    }
    .frame(width: 1200, height: 760)
    .environment(\.colorScheme, .dark)
}

// PHASE 2 — the comet outliving the crossing: the dot has arrived at B and the trail is still
// sweeping out behind it, frozen mid-sweep (`seekPulsePreview`)
// so a static render can show it at all: the live sweep is a `TimelineView`, and a one-frame
// snapshot catches it at phase 0 with the comet entirely off the segment. `played` equals
// each delta's `to` on purpose — the bar drops any delta that isn't the destination it's
// displaying, so these rows also prove that gate passes for a settled commit.
//
// Row 1 — forward 0.28 → 0.72: the delta is INSIDE the played fill, dimmed with ink, comet
//   travelling left→right toward B. Should read as the fill arriving, never as a gap.
// Row 2 — backward 0.72 → 0.28: the delta sits PAST the fill on bare track, lifted above it,
//   comet travelling right→left. Brighter than track, clearly below the fill.
// Row 3 — the same forward delta under Reduce Motion: the tint band with NO comet.
// Row 4 — a tiny 0.50 → 0.515 delta: below the minimum span, so nothing draws.
#Preview("scrub delta pulse (forward / backward / reduce motion)", traits: .fixedLayout(width: 1200, height: 760)) {
    ZStack {
        LinearGradient(colors: [.purple, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        VStack(spacing: 70) {
            indicatorPreviewBar(played: 0.72, delta: SeekDelta(from: 0.28, to: 0.72))
            indicatorPreviewBar(played: 0.28, delta: SeekDelta(from: 0.72, to: 0.28))
            indicatorPreviewBar(played: 0.72, delta: SeekDelta(from: 0.28, to: 0.72))
                .environment(\.seekPulsePreview, .reducedMotion)
            indicatorPreviewBar(played: 0.515, delta: SeekDelta(from: 0.50, to: 0.515))
        }
        .padding(60)
        .environment(\.seekPulsePreview, .sweeping(phase: 0.62))
    }
    .frame(width: 1200, height: 760)
    .environment(\.colorScheme, .dark)
}

// ── The accent previews ─────────────────────────────────────────────────────────────────────
// The two above pin the GEOMETRY of each state in the monochrome fallback; these two pin the
// LOOK of the same states once an artwork accent is in play. Each renders one state across the
// warm hue, the cool hue, and white — so a single render answers both "does the hue read over
// video" and "is the white fallback still the bar we shipped". Since the indicators are FLAT,
// the white row is the pre-accent bar exactly: any difference in it is a regression.

// ACCENT · the drag. What to look for: the concrete bead/sliver stays WHITE, opaque and flat (it
// is the honest position and must not take the poster's colour), while the ghost is a hollow
// silhouette outlined in the accent with a soft light around it, the split band's lift half
// carries the hue, and the bubble reads out in it. No gradient, no highlight, no bevel on either
// indicator — a handle that looks pressable is the bug this preview exists to catch.
#Preview("scrub accent — drag (dot / line × 3 accents)", traits: .fixedLayout(width: 1200, height: 1160)) {
    ZStack {
        LinearGradient(colors: [.purple, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        VStack(spacing: 62) {
            ForEach(ScrubAccentPreview.all, id: \.0) { _, accent in
                Group {
                    indicatorPreviewBar(played: 0.72, concrete: 0.28, mode: .scrub,
                                        bubble: "1:31:10")
                    indicatorPreviewBar(played: 0.28, concrete: 0.72, mode: .scrub,
                                        playhead: .line, bubble: "0:35:20")
                }
                .environment(\.scrubAccent, accent)
            }
        }
        .padding(60)
        .environment(\.seekPulsePreview, .dragging)
    }
    .frame(width: 1200, height: 1160)
    .environment(\.colorScheme, .dark)
}

// ACCENT · the settle loop, frozen mid-sweep. Per accent: a forward delta (the span lies INSIDE
// the played fill, so the band is ink and the accent arrives as the comet and the breath) and
// a backward one (the span is on bare track, so the band's lift half
// is the accent outright). The last row is Reduce Motion at the warm hue — the static band keeps
// its gentle tint, and there must be NO comet and NO breath anywhere in it.
#Preview("scrub accent — settle loop (ink / lift / reduce motion)", traits: .fixedLayout(width: 1200, height: 1340)) {
    ZStack {
        LinearGradient(colors: [.purple, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        VStack(spacing: 62) {
            ForEach(ScrubAccentPreview.all, id: \.0) { _, accent in
                Group {
                    indicatorPreviewBar(played: 0.72, delta: SeekDelta(from: 0.28, to: 0.72))
                    indicatorPreviewBar(played: 0.28, delta: SeekDelta(from: 0.72, to: 0.28),
                                        playhead: .line)
                }
                .environment(\.scrubAccent, accent)
            }
            indicatorPreviewBar(played: 0.72, delta: SeekDelta(from: 0.28, to: 0.72))
                .environment(\.scrubAccent, ScrubAccentPreview.ember)
                .environment(\.seekPulsePreview, .reducedMotion)
        }
        .padding(60)
        .environment(\.seekPulsePreview, .sweeping(phase: 0.62))
    }
    .frame(width: 1200, height: 1340)
    .environment(\.colorScheme, .dark)
}

// Incomplete media (unknown runtime): a dim track with the live elapsed ticking on the
// left, NO total/remaining, NO played fill, NO draggable handle — the honest "playing,
// length unknown, not seekable" form. Compare against the normal bar above it.
#Preview("indeterminate (unknown runtime)") {
    ZStack {
        LinearGradient(colors: [.purple, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        VStack(spacing: 90) {
            PlayerProgressBar(metrics: .tv, mode: .normal, indeterminate: false, played: 0.5,
                              buffered: 0.64, elapsed: "1:04:18", remaining: "-1:02:42",
                              elapsedSeconds: 3858, remainingSeconds: 3762)
            PlayerProgressBar(metrics: .tv, mode: .normal, indeterminate: true, played: 0,
                              elapsed: "0:42", remaining: "",
                              elapsedSeconds: 42, remainingSeconds: 0)
        }
        .padding(60)
    }
    .frame(width: 1200, height: 460)
    .environment(\.colorScheme, .dark)
}

#Preview("normal / focused / scrub") {
    ZStack {
        LinearGradient(colors: [.purple, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        VStack(spacing: 90) {
            PlayerProgressBar(metrics: .tv, mode: .normal, played: 0.5, buffered: 0.64,
                              elapsed: "1:04:18", remaining: "-1:02:42",
                              elapsedSeconds: 3858, remainingSeconds: 3762,
                              chapters: [0.12, 0.27, 0.41, 0.58, 0.74, 0.89])
            PlayerProgressBar(metrics: .tv, mode: .focused, played: 0.5, buffered: 0.64,
                              elapsed: "1:04:18", remaining: "-1:02:42",
                              elapsedSeconds: 3858, remainingSeconds: 3762,
                              chapters: [0.12, 0.27, 0.41, 0.58, 0.74, 0.89])
            PlayerProgressBar(metrics: .tv, mode: .scrub, playhead: .line,
                              played: 0.72, buffered: 0.81,
                              elapsed: "1:31:10", remaining: "-0:35:50",
                              elapsedSeconds: 5470, remainingSeconds: 2150,
                              chapters: [0.12, 0.27, 0.41, 0.58, 0.74, 0.89],
                              bubble: ScrubBubble(time: "1:31:10", chapter: "Chapter 7 · The Drift"))
        }
        .padding(60)
    }
    .frame(width: 1200, height: 700)
    .environment(\.colorScheme, .dark)
}

// The clamp regressions: scrubbed to the extremes at portrait-phone width (the case
// that put the playhead-centred bubble past the screen edges), plus a chapter title
// longer than the bar (the case that drove the bubble wider than the bar and made the
// centring fallback overhang BOTH edges — device-caught on iPad). The bubble must park
// inside the bar's span while the handle sits at the very end; the long title must
// ellipsize at the bar's width, never run past it.
#Preview("scrub bubble edge clamp (phone portrait)") {
    ZStack {
        LinearGradient(colors: [.purple, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        VStack(spacing: 120) {
            PlayerProgressBar(metrics: .phone, mode: .scrub, played: 0.003, buffered: 0.1,
                              elapsed: "0:00:21", remaining: "-1:47:52",
                              elapsedSeconds: 21, remainingSeconds: 6472,
                              bubble: ScrubBubble(time: "0:00:21", chapter: "Chapter 1 · Arrival"))
            PlayerProgressBar(metrics: .phone, mode: .scrub, played: 0.997, buffered: 1.0,
                              elapsed: "1:47:52", remaining: "-0:00:21",
                              elapsedSeconds: 6472, remainingSeconds: 21,
                              bubble: ScrubBubble(time: "1:47:52", chapter: "Chapter 12 · Credits"))
            PlayerProgressBar(metrics: .phone, mode: .scrub, played: 0.45, buffered: 0.6,
                              elapsed: "0:48:32", remaining: "-0:59:20",
                              elapsedSeconds: 2912, remainingSeconds: 3560,
                              bubble: ScrubBubble(
                                time: "0:48:32",
                                chapter: "Chapter 5 · The Improbably Long Chapter Title That Ran Past Both Screen Edges"
                              ))
        }
        .padding(.horizontal, PlayerMetrics.phonePadX)
    }
    .frame(width: 393, height: 760)
    .environment(\.colorScheme, .dark)
}

private func previewSampleCGImage() -> CGImage? {
    let w = 320, h = 180
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          )
    else { return nil }
    let colors = [CGColor(red: 0.14, green: 0.34, blue: 0.56, alpha: 1),
                  CGColor(red: 0.85, green: 0.45, blue: 0.22, alpha: 1)] as CFArray
    if let grad = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
        ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
    }
    return ctx.makeImage()
}

#Preview("scrub preview card — tvOS (loaded / loading / no trickplay)", traits: .fixedLayout(width: 1200, height: 820)) {
    let sample = previewSampleCGImage()
    ZStack {
        LinearGradient(colors: [.indigo.opacity(0.45), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        VStack(spacing: 290) {
            PlayerProgressBar(metrics: .tv, mode: .scrub, playhead: .line, played: 0.62, concrete: 0.28,
                              buffered: 0.80, elapsed: "1:18:04", remaining: "-0:48:56",
                              elapsedSeconds: 4684, remainingSeconds: 2936,
                              chapters: [0.12, 0.41, 0.58, 0.89],
                              bubble: ScrubBubble(
                                time: "1:18:04", chapter: "Chapter 7 · The Drift",
                                preview: ScrubPreview(aspectRatio: 16.0 / 9.0, image: sample)
                              ))
            PlayerProgressBar(metrics: .tv, mode: .scrub, playhead: .line, played: 0.04, concrete: 0.45,
                              buffered: 0.60, elapsed: "0:05:10", remaining: "-2:01:50",
                              elapsedSeconds: 310, remainingSeconds: 7310,
                              bubble: ScrubBubble(
                                time: "0:05:10", chapter: "Chapter 1 · Opening",
                                preview: ScrubPreview(aspectRatio: 16.0 / 9.0, image: nil)
                              ))
        }
        .padding(.horizontal, 80)
        .padding(.top, 260)
    }
    .frame(width: 1200, height: 820)
    .environment(\.colorScheme, .dark)
}

#Preview("scrub preview card — phone landscape", traits: .fixedLayout(width: 852, height: 393)) {
    let sample = previewSampleCGImage()
    ZStack {
        LinearGradient(colors: [.indigo.opacity(0.45), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
        PlayerProgressBar(metrics: .phone, mode: .scrub, playhead: .line, played: 0.55, concrete: 0.25,
                          buffered: 0.75, elapsed: "0:58:12", remaining: "-0:47:18",
                          elapsedSeconds: 3492, remainingSeconds: 2838,
                          chapters: [0.15, 0.5, 0.8],
                          bubble: ScrubBubble(
                            time: "0:58:12", chapter: "Chapter 4 · Heist",
                            preview: ScrubPreview(aspectRatio: 16.0 / 9.0, image: sample)
                          ))
            .padding(.horizontal, PlayerMetrics.phonePadX)
            .padding(.bottom, PlayerMetrics.phone.scrubberBottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
    .frame(width: 852, height: 393)
    .environment(\.colorScheme, .dark)
}
#endif
