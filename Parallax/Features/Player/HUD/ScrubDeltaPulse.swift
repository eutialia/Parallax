import SwiftUI
import ParallaxFeatures

extension EnvironmentValues {
    /// Pins the scrub indicators into one renderable state, bypassing the pulse's arming
    /// delay, its live sweep, and the travel/dissolve animations. Nil (the default)
    /// everywhere in the app — this is the render hook, and it exists because none of the
    /// states the diagnostic previews need is otherwise reachable from a snapshot: a
    /// one-frame render of the live sweep catches phase 0 (comet entirely off the segment),
    /// the travel is over before a second frame exists, and `accessibilityReduceMotion` is a
    /// read-only environment value.
    @Entry var seekPulsePreview: ScrubDeltaPulse.PreviewState? = nil

    /// The artwork hue the scrub bar's PROVISIONAL elements are painted in — the ghost handle,
    /// the span band, the comet and its breath, the arrival bloom. Nothing that carries
    /// information reads it (see `PlayerProgressBar.accent`).
    ///
    /// An environment value rather than an init parameter: four views in two files want the same
    /// colour, it is a property of the SESSION (one item, one poster, one hue) and not of any one
    /// bar, and every surface that mounts a bar would otherwise have to know the accent exists
    /// just to forward it. `PlayerView` sets it once on the player root; `.white` — the default —
    /// is the monochrome bar, which is what every preview, test, and non-player caller gets.
    @Entry var scrubAccent: Color = .onArt
}

/// The tinted stretch between two points on the track: the drag's concrete→virtual gap, and
/// the committed jump's A→B span under `ScrubDeltaPulse`.
///
/// ONE compositing rule covers every case, because a band is only ever legible against what
/// it sits on: it is INK where it lies over the solid played fill and a LIFT where it lies
/// over bare track, split at the fill's own edge. That rule reduces to the two forms the
/// device review approved — a settled forward jump is entirely inside the fill (all ink, the
/// fill reading as provisional), a settled backward one is entirely past it (all lift, a band
/// brighter than the track vacating) — and it is also the only rule that survives the fill
/// EDGE MOVING, which is exactly what the concrete indicator's travel does to it.
struct ScrubSpanBand<Overlay: View>: View {
    let span: SeekDelta
    /// The played fill's leading edge as a 0...1 track fraction — where the band flips from
    /// ink to lift.
    let fillEdge: Double
    /// The track's full span in points; the 0...1 fractions resolve against it.
    let width: CGFloat
    let height: CGFloat
    /// `PlayerMetrics.u` — the phone/tv scale the minimum span rides.
    let unit: CGFloat
    /// Scales both tints. The drag preview runs under 1 so the band never competes with the
    /// scrub bubble sitting directly above it; the in-flight pulse runs at full strength.
    var intensity: Double = 1
    @ViewBuilder var overlay: () -> Overlay

    /// The provisional hue. It colours the LIFT half (the band over bare track); the ink half
    /// stays ink, because ink is a shadow over the played fill and shadows aren't tinted.
    @Environment(\.scrubAccent) private var accent

    var body: some View {
        let points = CGFloat(span.upper - span.lower) * width
        if points >= ScrubTravel.minimumSpan(unit: unit) {
            Rectangle()
                .fill(LinearGradient(stops: Self.stops(span: span, fillEdge: fillEdge,
                                                       intensity: intensity, accent: accent),
                                     startPoint: .leading, endPoint: .trailing))
                .overlay { overlay() }
                // The comet above is ADDITIVE, and additive light needs a defined backdrop.
                // Without this group it would blend against whatever the window happens to have
                // behind the bar — which is the movie, so the comet's brightness would depend
                // on the frame under it. Grouping pins it to the band.
                .compositingGroup()
                .frame(width: points, height: height)
                // Two clips, and they are different shapes on purpose: the band's own rect
                // keeps the overlay inside the span and butts the band flush against the
                // played fill (a capsule here would leave crescent gaps at the join), while
                // the bar's capsule below rounds it only where the TRACK actually ends.
                .clipped()
                .offset(x: CGFloat(span.lower) * width)
                .frame(width: width, height: height, alignment: .leading)
                .clipShape(Capsule())
        }
    }

    static func stops(span: SeekDelta, fillEdge: Double, intensity: Double,
                      accent: Color = .onArt) -> [Gradient.Stop] {
        let split = splitLocation(span: span, fillEdge: fillEdge)
        let ink = Color.playerInkPulse.opacity(intensity)
        let lift = accent.scrubPulse.opacity(intensity)
        // Duplicated locations = a hard edge exactly on the fill's own edge, which is where
        // the eye already sees one. A split of 0 or 1 collapses to a single flat tint.
        return [
            .init(color: ink, location: 0),
            .init(color: ink, location: split),
            .init(color: lift, location: split),
            .init(color: lift, location: 1),
        ]
    }

    /// Where the fill's edge falls inside the band, as the band's own 0...1 coordinate.
    static func splitLocation(span: SeekDelta, fillEdge: Double) -> Double {
        let width = span.upper - span.lower
        guard width > 0 else { return fillEdge >= span.upper ? 1 : 0 }
        return ((fillEdge - span.lower) / width).unitClamped
    }
}

extension ScrubSpanBand where Overlay == EmptyView {
    init(span: SeekDelta, fillEdge: Double, width: CGFloat, height: CGFloat,
         unit: CGFloat, intensity: Double = 1) {
        self.init(span: span, fillEdge: fillEdge, width: width, height: height,
                  unit: unit, intensity: intensity) { EmptyView() }
    }
}

/// The travelling highlight over a scrub's delta segment, alive from the commit
/// (`PlayerViewModel.seekSpan`, i.e. the `SeekFlight` window) until the crossing that the
/// landing launches has run. It says two things the still bar can't: the jump is still in
/// flight, and which way it went.
///
/// While the seek is in flight the sweep loops on its own as the "still going" signal — the
/// concrete indicator is parked at A that whole time. It becomes the dot's motion TRAIL on the
/// beat the engine lands: the dot leaves A there and crosses faster (`ScrubTravel.seconds` vs
/// `sweepSeconds`), so one more sweep runs behind it and only then goes out.
///
/// Never mounts or unmounts with the seek: it draws nothing when idle and owns its own
/// fade, so the bar's ZStack (whose transactions the handle and fill also ride) never has to
/// animate a structural change to make this appear.
struct ScrubDeltaPulse: View {
    /// See `EnvironmentValues.seekPulsePreview`.
    enum PreviewState: Equatable {
        /// Freeze the comet at this 0...1 sweep phase.
        case sweeping(phase: Double)
        /// Draw the Reduce Motion form: the tint band, no comet.
        case reducedMotion
        /// Mid-drag: the virtual ghost fully up beside the concrete indicator.
        case dragging
        /// Mid-travel: the concrete indicator `progress` of the way from A to B with the
        /// ghost part-dissolved, and the comet frozen at `phase` behind it.
        case traveling(progress: Double, phase: Double)
    }

    /// The live flight, or nil once the engine has landed. Nil doesn't unmount anything — it
    /// starts the crossing this trails, and then the fade-out; `shown` keeps drawing the last
    /// span until both have finished.
    let flight: SeekSpan?
    /// The played fill's leading edge right now — which during the travel is the moving
    /// concrete indicator, not the destination.
    let fillEdge: Double
    /// The track's full span in points; the 0...1 fractions resolve against it.
    let width: CGFloat
    let height: CGFloat
    /// `PlayerMetrics.u` — the phone/tv scale the glint's minimum width rides.
    let unit: CGFloat
    /// The seek is provisional until it lands, so all of it — band, comet, breath — is painted
    /// in the accent.
    @Environment(\.scrubAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.seekPulsePreview) private var preview

    /// What's currently drawn. Trails `flight` on both edges: by `seekPulse` going up, by the
    /// crossing plus the fade coming down.
    @State private var shown: SeekSpan?
    @State private var visible = false
    /// Phase anchor. Re-stamped whenever a new FLIGHT arms, so a re-scrub's sweep starts at the
    /// leading edge of its own span instead of picking up the old one's phase mid-segment.
    @State private var sweepStart = Date.now

    var body: some View {
        ZStack(alignment: .leading) {
            if let drawn { segment(drawn) }
        }
        .frame(width: width, height: height, alignment: .leading)
        .opacity(preview == nil ? (visible ? 1 : 0) : 1)
        .animation(ScrubTravel.pulseFade, value: visible)
        .allowsHitTesting(false)
        .task(id: flight?.id) { await follow(flight) }
    }

    /// A pinned preview draws straight off the input: the state machine below runs in a
    /// `.task`, which a preview's single render frame may never reach.
    ///
    /// While the armed flight is still the live one it draws the LIVE fractions rather than the
    /// armed copy: a duration republish mid-hold moves them, and the span is a pure render
    /// input. `shown` only outlives the flight for the crossing and its fade-out.
    private var drawn: SeekDelta? {
        guard preview == nil else { return flight?.delta }
        guard let shown else { return nil }
        return flight?.id == shown.id ? flight?.delta : shown.delta
    }

    private func follow(_ flight: SeekSpan?) async {
        guard preview == nil else { return }
        guard let flight else {
            // The seek landed and the crossing it trails starts now: keep sweeping under the
            // concrete indicator for its whole travel, then go out. Under Reduce Motion the
            // indicator jumps instead of crossing, so there is nothing to trail.
            if !reduceMotion {
                try? await Task.sleep(for: .seconds(ScrubTravel.seconds))
                guard !Task.isCancelled else { return }
            }
            visible = false
            try? await Task.sleep(for: .seconds(ScrubTravel.fadeSeconds))
            guard !Task.isCancelled else { return }
            shown = nil
            return
        }
        // A COLD arm waits out `seekPulse` — a seek that lands inside it never draws at all,
        // and keeps its glide.
        // A re-scrub while the pulse is already up swaps to the new span immediately: the
        // delay exists to suppress flashes, and there is nothing to suppress once the user
        // is already watching a pulse. The direction flip IS the feedback for the re-scrub.
        if shown == nil {
            try? await Task.sleep(for: PlayerWait.seekPulse)
            guard !Task.isCancelled else { return }
        }
        sweepStart = .now
        shown = flight
        visible = true
    }

    private func segment(_ delta: SeekDelta) -> some View {
        ScrubSpanBand(span: delta, fillEdge: fillEdge, width: width,
                      height: height, unit: unit) {
            glintLayer(delta, span: CGFloat(delta.upper - delta.lower) * width)
        }
    }

    /// Reduce Motion draws no comet and no breath at all. The tint band alone is the static
    /// differentiated fill the guideline asks for — it still carries "this stretch is in
    /// flight", just without the travel that says which way.
    @ViewBuilder
    private func glintLayer(_ delta: SeekDelta, span: CGFloat) -> some View {
        switch preview {
        case .sweeping(let phase), .traveling(_, let phase):
            sweep(delta, span: span, phase: phase)
        case .reducedMotion, .dragging:
            EmptyView()
        case nil where !reduceMotion:
            TimelineView(.animation) { context in
                sweep(delta, span: span,
                      phase: Self.phase(at: context.date, since: sweepStart))
            }
        case nil:
            EmptyView()
        }
    }

    /// The two things that ride the sweep phase: the whole span breathing under the comet, and
    /// the comet itself. Both additive — light laid ON the band, not paint mixed into it, which
    /// is what keeps them legible over the dark ink half and the bright fill alike.
    private func sweep(_ delta: SeekDelta, span: CGFloat, phase: Double) -> some View {
        ZStack {
            accent
                .opacity(ScrubTravel.breath(atPhase: phase))
                .blendMode(.plusLighter)
            glint(delta, span: span, phase: phase)
        }
    }

    private func glint(_ delta: SeekDelta, span: CGFloat, phase: Double) -> some View {
        let glintWidth = ScrubTravel.cometWidth(span: span, unit: unit)
        // Travel far enough that the comet clears the segment entirely at both ends — which is
        // what lets the sweep restart at phase 0 with no visible snap: at either extreme it's
        // fully outside the `.clipped()` rect, so there is nothing on screen to jump.
        let travel = (span + glintWidth) / 2
        let x = (delta.isForward ? travel : -travel) * (phase * 2 - 1)
        return LinearGradient(
            gradient: .scrubComet(accent, forward: delta.isForward),
            startPoint: delta.isForward ? .leading : .trailing,
            endPoint: delta.isForward ? .trailing : .leading
        )
        .frame(width: glintWidth)
        .offset(x: x)
        // Additive, so the comet is a light passing over the span rather than a paler paint
        // stroke across it — the difference between a trail and a smear on the ink half.
        .blendMode(.plusLighter)
    }

    /// Wall-clock → 0..<1 sweep phase. Pure so the ramp (and its wrap) is testable without a
    /// running timeline.
    static func phase(at date: Date, since start: Date) -> Double {
        let turns = date.timeIntervalSince(start) / ScrubTravel.sweepSeconds
        return turns - turns.rounded(.down)
    }
}

/// The concrete indicator's arrival flare: a soft radial pool of the accent that swells under the
/// head as it touches down at B and is gone a beat later. Additive (`plusLighter`) because it is
/// LIGHT — a normal-blended halo over video reads as a smudge, and over the bright played fill it
/// reads as dirt. Zero opacity draws nothing, which is its resting state, and the resting state is
/// the whole film: the solid handle is flat white with no glow of its own, and this is the one
/// moment it is allowed any.
struct ScrubArrivalBloom: View {
    let diameter: CGFloat
    let opacity: Double

    @Environment(\.scrubAccent) private var accent

    var body: some View {
        Circle()
            .fill(RadialGradient(
                gradient: .scrubBloom(accent),
                center: .center, startRadius: 0, endRadius: diameter / 2
            ))
            .frame(width: diameter, height: diameter)
            .blendMode(.plusLighter)
            .opacity(opacity)
            .allowsHitTesting(false)
    }
}
