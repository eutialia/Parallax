import SwiftUI
import ParallaxFeatures

/// The single layered progress bar for every platform and state — replaces the iOS
/// `Slider`, the tvOS focusable bar, and the old `ScrubBar`. Monochrome white over the
/// video scrim, panel-less. The track runs the full row width with the time labels
/// UNDER its two ends, so the chips above the bar and the tabs below the times each keep
/// one side; during `.scrub` the labels fade out — the floating bubble carries the time. Visual only: `played` is a 0...1 fraction the caller
/// supplies (live playback, a drag preview, or the reducer's scrub head). When
/// `onScrubChanged`/`onScrubEnded` are set (iOS), a drag anywhere on the bar scrubs
/// RELATIVE to the current position — grabbing the bar is grabbing the handle, from
/// wherever the finger lands; a plain tap is inert (no jump-to-tap seeking). tvOS
/// leaves the handlers nil and drives seeking via the remote, so no drag gesture is
/// attached there.
/// The floating callout rendered above the scrub playhead: timestamp, optional chapter caption,
/// and optional scene preview card bundled as one value so every element above the track appears,
/// tracks, and dismisses together.
struct ScrubBubble: Equatable {
    let time: String
    var chapter: String? = nil
    var preview: ScrubPreview? = nil
}

struct PlayerProgressBar: View {
    enum Mode: Equatable { case normal, focused, scrub }

    /// The playhead's form while scrubbing — and with it the form of the virtual indicator
    /// that ghosts it, since a ghost is only legible as a ghost of something. Every scrub
    /// surface uses the tall pill (`.line`): a finger, a double-tap burst, a swipe and a click
    /// step all morph the bar into it, which is the grammar the bar shipped with. `.dot` keeps the bead through the scrub, and is what the diagnostic previews use
    /// to show the two side by side. Only `.scrub` reads this at all: `.normal` and `.focused`
    /// are the dot everywhere.
    enum Playhead: Equatable { case dot, line }

    let metrics: PlayerMetrics
    var mode: Mode = .normal
    var playhead: Playhead = .dot
    /// No known runtime (incomplete media playing with an `.indefinite` duration): the timeline
    /// isn't scrubbable, so suppress the draggable handle and the played fill — the bar becomes a
    /// dim track carrying only the live elapsed label. The caller also blanks `remaining` and the
    /// scrub handlers. Derived once from `vm.hasKnownDuration` in `init(vm:)`.
    var indeterminate: Bool = false
    let played: Double
    /// The honest playback position while a scrub previews somewhere ELSE on the bar — the
    /// CONCRETE indicator. Nil is the single-indicator bar, where `played` is both the fill
    /// and the handle. Non-nil splits them: the fill and the solid handle stay here, on where
    /// the (scrub-paused) video actually is, and `played` becomes the VIRTUAL position the
    /// gesture is aiming at — the ghost handle, the bubble, and the time readout.
    var concrete: Double? = nil
    /// 0...1 fraction the buffer extends to — the spec's middle layer (track
    /// `white 0.20` → buffered `white 0.36` → played `#fff`). Seeks inside it are
    /// instant (no server round-trip), so it doubles as the scrub affordance.
    /// Nil hides the layer (nothing buffered around the playhead).
    var buffered: Double? = nil
    /// The in-flight seek (`PlayerViewModel.seekSpan`) — the A→B stretch `ScrubDeltaPulse`
    /// sweeps and the concrete indicator crosses while the engine is still landing, plus the
    /// flight id every one of those animations is keyed on. Nil at rest, and nil while a
    /// gesture is still previewing: nothing is in flight until a commit.
    var flight: SeekSpan? = nil
    let elapsed: String
    let remaining: String
    /// Seconds behind `elapsed`/`remaining` (and the bubble). They drive the
    /// `.numericText` content transitions, so an animated scrub change rolls the
    /// digits instead of cross-fading the whole label; unanimated updates (live
    /// playback ticks) run no transition either way.
    let elapsedSeconds: Double
    let remainingSeconds: Double
    /// Chapter start fractions (0...1); ticks render in every mode so the bar keeps
    /// its chapter landmarks across the HUD↔scrub switch instead of popping them in.
    var chapters: [Double] = []
    /// The parts of the bar (0...1) the file holds no pictures for. Playback jumps over them.
    var emptyStretches: [ClosedRange<Double>] = []
    /// Floating callout above the handle (timestamp, optional chapter, optional preview card).
    /// Bundled as a single optional value so every element above the track appears and dismisses
    /// as one unit.
    var bubble: ScrubBubble? = nil
    /// iOS drag handlers (nil on tvOS).
    var onScrubChanged: ((Double) -> Void)? = nil
    var onScrubEnded: ((Double) -> Void)? = nil
    /// Drives the floating bubble's `.numericText` digit roll on its OWN transaction,
    /// decoupled from the scrub head's position animation — so tvOS analog scrub can pin
    /// the head 1:1 (accurate at 24fps, display == the value Select commits) while the
    /// timestamp still rolls. The position-free half of the "aliveness" that the single
    /// position spring used to bundle together with the accuracy-killing glide. Nil =
    /// ambient behavior (iOS drag, the full-HUD scrubber), so those paths are untouched.
    var scrubDigitRoll: Animation? = nil
    /// Whether this instance reports itself to `PlayerPullToDismiss`'s no-pull exclusion zone
    /// (iOS only — see `pullToDismissExclusion` below). False while the bar rides a double-tap
    /// dome over the hidden chrome: nothing can start a drag there, so a zone is inert, and the
    /// dome's `TimelineView(.animation)` would re-declare the preference on every tick and trip
    /// SwiftUI's "PullExclusionZonesKey tried to update multiple times per frame".
    var reportsPullExclusion: Bool = true
    /// Freezes exclusion geometry updates while a pull-to-dismiss drag/spring-back is moving the
    /// whole player surface, without clearing the rest-position exclusion zone.
    var suspendPullExclusion: Bool = false

    /// The hue every PROVISIONAL element of the bar is painted in — the ghost handle, the span
    /// band, the comet and its breath, the arrival bloom. Everything that carries INFORMATION
    /// stays white: the played fill, the solid handle, the time labels, the chapter ticks, and
    /// the scrub bubble's timestamp and chapter caption. A fact shouldn't change colour with the
    /// poster, and the bubble is the most load-bearing fact on the bar — it floats over live
    /// video with nothing but a drop shadow behind it, and `ArtworkAccent`'s band is an HSB one
    /// (`brightness >= 0.70` is `max(r,g,b)`, not luminance), so a saturated blue that passes it
    /// can still read as dark ink over a bright frame. White cannot fail.
    @Environment(\.scrubAccent) private var accent

    private var trackH: CGFloat { metrics.trackHeight }
    private var labelSize: CGFloat { metrics.timeLabelSize }
    /// Reserve the tallest handle of ANY mode, not just the current one, so the row —
    /// and with it the track's vertical center — is identical across normal/focused/
    /// scrub and the HUD↔scrub switch can't shift the bar.
    private var rowHeight: CGFloat { metrics.progressTrackRowHeight }

    /// The scrub handle's tall-pill form: `.scrub` on a line-grammar surface, where the
    /// playhead is a vertical sliver rather than a bead. Three geometry properties asked the
    /// same question; this is the answer, once.
    private var isScrubLine: Bool { mode == .scrub && playhead == .line }

    /// Whether the floating bubble (time, optional chapter, optional preview card) is showing.
    private var showsFloatingBubble: Bool { !indeterminate && bubble != nil }

    var body: some View {
        VStack(spacing: metrics.progressLabelGap) {
            GeometryReader { geo in
                let w = geo.size.width
                let p = played.unitClamped
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.20)).frame(height: trackH)
                    if let buffered {
                        Capsule().fill(.white.opacity(0.36))
                            .frame(width: w * buffered.unitClamped, height: trackH)
                    }
                    // No played fill / handle without a known runtime — there's no fraction to
                    // show and nothing to grab. The dim track + live elapsed label carry it.
                    // When the duration lands, `indeterminate` flips false and these elements
                    // insert with no transition: a one-time pop, accepted (a crossfade here fights
                    // the normal↔scrub morph and the reserved-geometry invariant).
                    if !indeterminate {
                        ScrubIndicators(concrete: concrete?.unitClamped,
                                        flight: flight,
                                        width: w) { indicators in
                            // The concrete indicator's drawn x. At rest the travel offset is
                            // exactly 0, so this collapses to `w * played` and the caller's
                            // own position animation still owns the playhead.
                            let cx = min(max(w * (concrete ?? played).unitClamped
                                             + indicators.travelOffset, 0), w)
                            let cf = w > 0 ? cx / w : 0

                            Capsule().fill(.white).frame(width: cx, height: trackH)

                            // The gap the gesture has opened up, differentiated but kept well
                            // under the pulse's strength — the scrub bubble sits directly over
                            // this stretch and must stay the loudest thing on the bar.
                            if let concrete {
                                ScrubSpanBand(span: SeekDelta(from: concrete.unitClamped, to: p),
                                              fillEdge: cf, width: w, height: trackH,
                                              unit: metrics.u, intensity: 0.6)
                            }

                            ScrubDeltaPulse(flight: flight, fillEdge: cf, width: w,
                                            height: trackH, unit: metrics.u)

                            // Above the played fill: a stretch playback jumped over was
                            // never played.
                            ForEach(emptyStretches, id: \.lowerBound) { stretch in
                                Rectangle()
                                    .fill(Color.playerInk.opacity(0.6))
                                    .frame(width: max(w * (stretch.upperBound - stretch.lowerBound), metrics.chapterTickWidth),
                                           height: trackH)
                                    .offset(x: w * stretch.lowerBound)
                            }

                            ForEach(chapters, id: \.self) { c in
                                Rectangle()
                                    .fill(c <= cf ? Color.playerInk.opacity(0.5) : .white.opacity(0.5))
                                    .frame(width: metrics.chapterTickWidth, height: trackH)
                                    .offset(x: w * c.unitClamped - metrics.chapterTickWidth / 2)
                            }

                            // Drawn at the virtual position always — invisible (opacity 0) on
                            // the single-indicator bar, so nothing structural changes when a
                            // gesture summons it.
                            handle(ghost: true)
                                .opacity(indicators.ghostOpacity)
                                // The dissolve is the crossing's second beat and runs on its
                                // own curve, so it can't ride the travel's transaction. A nil
                                // animation is the ghost APPEARING (a gesture summoning it, and
                                // Reduce Motion's instant hand-back), which must not fade in.
                                .animation(indicators.ghostFade, value: indicators.ghostOpacity)
                                .offset(x: w * p - handleWidth / 2)

                            handle(ghost: false)
                                // Behind the head, so the flare reads as the bead landing IN a
                                // pool of its own light rather than as a second disc over it.
                                .background {
                                    // Off the handle's LONG side, so the line grammar's flare is
                                    // a pool around a tall sliver rather than a 7pt-wide dab.
                                    ScrubArrivalBloom(
                                        diameter: max(handleWidth, handleHeight) * 1.9,
                                        opacity: indicators.bloom)
                                }
                                // The bloom is ADDITIVE, and additive light needs a defined
                                // backdrop — the rule `ScrubSpanBand` states for the comet, and
                                // the bloom is the same construct. Without this group its blend
                                // would reach the MOVIE: invisible over a bright frame, glaring
                                // over a black one, i.e. the flare's strength decided by whatever
                                // shot the seek happened to land on. Grouping pins it to the
                                // handle it belongs to, so it renders the same over any frame.
                                .compositingGroup()
                                .offset(x: cx - handleWidth / 2)
                        }
                    }

                    if !indeterminate, let bubble {
                        bubbleView(bubble)
                            .modifier(ClampedBubblePosition(
                                barWidth: w, playheadX: w * p,
                                estimatedWidth: estimatedBubbleWidth(for: bubble),
                                estimatedHeight: estimatedBubbleHeight(for: bubble),
                                clearance: 14 * metrics.u))
                            .transition(.opacity)
                    }
                }
                .frame(height: rowHeight, alignment: .center)
                #if os(tvOS)
                // No drag gesture on tvOS (the bar lives in a focusable Button) —
                // an extended hit rect would grow the Button's focus geometry.
                .contentShape(Rectangle())
                #else
                // Hit area only — visuals unchanged. The bar row is ~22-32pt;
                // the extension reaches the HIG 44pt touch floor and covers the
                // (non-interactive, scrub-faded) time labels below, so a grab
                // aimed slightly low still starts the scrub. BOTTOM-only by
                // construction: the chips sit directly above.
                .contentShape(BottomExtendedRectangle(bottomExtension: grabExtension))
                // Same reach as the hit shape above: a drag that starts where a
                // scrub CAN start must never become a pull-to-dismiss.
                .pullToDismissExclusion(
                    extendingBottom: grabExtension,
                    active: reportsPullExclusion,
                    suspended: suspendPullExclusion
                )
                #endif
                .modifier(ScrubGesture(width: w, played: p,
                                       onChanged: onScrubChanged, onEnded: onScrubEnded))
            }
            .frame(height: rowHeight)

            // Labels under the track ends. Opacity-hidden while the floating bubble is up (never a
            // structural `if`): the row's height is part of the bar's reserved geometry, and
            // unmounting it would shift the track on the HUD↔scrub switch — the exact jump
            // `rowHeight` exists to prevent.
            HStack(alignment: .firstTextBaseline, spacing: metrics.progressRowGap) {
                Text(elapsed)
                    .font(.player(labelSize, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText(value: elapsedSeconds))
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
                Text(remaining)
                    .font(.player(labelSize, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText(value: remainingSeconds))
                    .foregroundStyle(.white.opacity(0.62))
            }
            .frame(height: metrics.timeRowHeight)
            .opacity(mode == .scrub || showsFloatingBubble ? 0 : 1)
        }
    }

    /// How far the grab reaches below the track: over the times, and at least to the 44pt floor.
    private var grabExtension: CGFloat {
        max(metrics.progressLabelGap + metrics.timeRowHeight, 44 - rowHeight)
    }

    private var handleWidth: CGFloat {
        switch mode {
        case .normal: metrics.handleDiameter
        case .focused: metrics.handleDiameterFocused
        case .scrub: isScrubLine ? metrics.scrubHandleWidth : metrics.handleDiameter
        }
    }

    /// ONE view identity across all three modes — width/height/radius retarget on a
    /// mode flip instead of crossfading two handle views. The structural `switch`
    /// this replaces ghosted during the normal↔scrub transition: the outgoing dot
    /// froze at its removal-time offset while the incoming pill tracked the finger,
    /// reading as a misaligned dot beside the scrub line (device-caught).
    ///
    /// `ghost` is the same silhouette hollowed out: a translucent fill under a bright outline,
    /// so the virtual indicator reads as an unfilled copy of the concrete one rather than as a
    /// second, weaker playhead. Both are FLAT — one tint each, no gradient, no specular, no
    /// bevel. A material here reads as a button, and the bar is a bar.
    ///
    /// Colour splits the pair: the hollow form is provisional, so it wears the artwork accent
    /// and the soft light that goes with it; the solid one is the honest position, so it stays
    /// plain white and never glows.
    private func handle(ghost: Bool) -> some View {
        RoundedRectangle(cornerRadius: handleCornerRadius, style: .continuous)
            .fill(ghost ? accent.opacity(0.22) : .white)
            .frame(width: handleWidth, height: handleHeight)
            .overlay {
                RoundedRectangle(cornerRadius: handleCornerRadius, style: .continuous)
                    .strokeBorder(accent.opacity(0.9), lineWidth: 2 * metrics.u)
                    .opacity(ghost ? 1 : 0)
            }
            .modifier(ScrubGhostGlow(color: accent, radius: ghost ? 7 * metrics.u : 0))
            .overlay {
                Circle().strokeBorder(.white.opacity(0.55), lineWidth: 3 * metrics.u)
                    .padding(-3 * metrics.u)
                    .opacity(!ghost && mode == .focused ? 1 : 0)
            }
            .shadow(color: .black.opacity(ghost ? 0.35 : 0.5),
                    radius: (mode == .scrub ? 5 : 2) * metrics.u, y: 1)
    }

    private var handleHeight: CGFloat {
        switch mode {
        case .normal: metrics.handleDiameter
        case .focused: metrics.handleDiameterFocused
        case .scrub: isScrubLine ? trackH + 22 * metrics.u : metrics.handleDiameter
        }
    }

    private var handleCornerRadius: CGFloat {
        isScrubLine ? 5 * metrics.u : handleWidth / 2
    }

    /// No `.fixedSize()` on the stack: `.position` forwards the bar's width as the
    /// proposal (render-proven — a `frame(maxWidth:)` here filled to it), so the chapter
    /// title truncates with an ellipsis at the bar's span instead of driving the whole
    /// (`ClampedBubblePosition`-measured) bubble wider than the bar, where the clamp's
    /// centring fallback would overhang BOTH screen edges (device-caught on iPad). The
    /// stack still sizes to content, so the clamp's edge-parking keeps working. The time
    /// keeps its own `.fixedSize()` — a timestamp must never truncate or wrap.
    private func bubbleView(_ bubble: ScrubBubble) -> some View {
        VStack(spacing: bubble.preview != nil ? metrics.scrubPreviewGap : 10 * metrics.u) {
            if let preview = bubble.preview {
                previewCard(preview)
            }
            VStack(spacing: 10 * metrics.u) {
                Text(bubble.time)
                    .font(.player(metrics.scrubBubbleSize, weight: .bold).monospacedDigit())
                    .contentTransition(.numericText(value: elapsedSeconds))
                    .modifier(OptionalDigitRoll(animation: scrubDigitRoll, value: elapsedSeconds))
                    // White, not the accent: the bubble is the one piece of CONTENT the scrub HUD
                    // exists to show, and it sits over live video behind nothing but a shadow. See
                    // `accent` above for why the artwork band is no contrast floor.
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 20 * metrics.u, y: 2)
                    .fixedSize()
                if let chapter = bubble.chapter {
                    Text(chapter)
                        .font(.player(metrics.scrubChapterSize, weight: .medium))
                        .foregroundStyle(.white.opacity(0.74))
                        .lineLimit(1)
                }
            }
        }
    }

    private func estimatedBubbleWidth(for bubble: ScrubBubble) -> CGFloat {
        bubble.preview.map { metrics.scrubPreviewSize(aspectRatio: $0.aspectRatio).width } ?? 0
    }

    private func estimatedBubbleHeight(for bubble: ScrubBubble) -> CGFloat {
        let textHeight = metrics.scrubBubbleSize * 1.2
            + (bubble.chapter != nil ? 10 * metrics.u + metrics.scrubChapterSize * 1.25 : 0)
        guard let preview = bubble.preview else { return textHeight }
        return metrics.scrubPreviewSize(aspectRatio: preview.aspectRatio).height
            + metrics.scrubPreviewGap + textHeight
    }

    private func previewCard(_ preview: ScrubPreview) -> some View {
        let size = metrics.scrubPreviewSize(aspectRatio: preview.aspectRatio)
        let shape = RoundedRectangle(cornerRadius: metrics.scrubPreviewCornerRadius, style: .continuous)
        return ZStack {
            shape.fill(.black.opacity(0.65))
            if let image = preview.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.white.opacity(0.18), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.55), radius: 14 * metrics.u, y: 4 * metrics.u)
        .accessibilityHidden(true)
    }
}
