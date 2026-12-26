import SwiftUI
import ParallaxFeatures

/// What the bar draws for the concrete/virtual pair this frame. One value rather than three
/// anonymous `Double`s, because the ghost's fade needs its own curve: the crossing and the
/// dissolve are two beats, and the second one cannot ride the first one's transaction.
struct ScrubIndicatorState {
    /// The concrete indicator's displacement from where the bar's own inputs place it. Exactly
    /// 0 at rest, which is what keeps the resting bar a pure function of its inputs.
    let travelOffset: CGFloat
    let ghostOpacity: Double
    /// The curve the ghost's opacity change runs on, or nil for an instant one.
    let ghostFade: Animation?
    let bloom: Double
}

/// Owns the only two things in the concrete/virtual model that need MEMORY: the concrete
/// indicator's travel to the virtual one when the seek LANDS, and the arrival flare that lights
/// as it touches down. It draws nothing — it hands the bar a `ScrubIndicatorState` and leaves
/// every point of geometry where it already lived.
///
/// Both are "which flight have I launched", an integer compare against `SeekFlight.id`, and
/// that shape is load-bearing three times over. The first frame of a commit is already correct
/// (a POSITION mirror updated from `onChange` would flash the destination before jumping back
/// to the origin — `retained` below is such a mirror, but it never sources a position while the
/// flight is live, so lagging a frame costs it nothing). The resting values are exactly 0 and 0,
/// so the callers' own position animations (the mini bar's click-seek spring, the tvOS analog
/// 1:1 pin) keep owning the playhead. And a duration republish mid-flight — a re-anchor's
/// `applyDuration` moving every fraction by a frame's worth — cannot restart a crossing, because
/// no animation here is keyed on a fraction.
///
/// The crossing is earned by the LANDING, which is the beat the model drops the flight on — so
/// this keeps its own copy of the span to cross (`retained`), because by then the model has
/// nothing left to hand over.
///
/// There is no state for "the gesture ended but the commit hasn't arrived": the view model
/// publishes `.previewing` → `.committed` on the beat the finger lifts, so there is no gap to
/// sleep through and nothing to remember across it.
///
/// It's a separate view because `PlayerProgressBar` must stay a pure value type: a private
/// `@State` on the struct would make its memberwise init file-private, and the
/// `init(vm:)` convenience in `PlayerProgressBar+Model.swift` is built on that init.
struct ScrubIndicators<Content: View>: View {
    /// The concrete indicator's fraction while a gesture previews a seek; nil on the
    /// single-indicator bar. Already clamped.
    let concrete: Double?
    /// The committed jump and its identity, or nil when nothing is in flight.
    let flight: SeekSpan?
    /// The track's full span in points.
    let width: CGFloat
    @ViewBuilder let content: (ScrubIndicatorState) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.seekPulsePreview) private var preview

    /// The flight whose crossing has been LAUNCHED — which is when that flight ENDS. Until
    /// then the concrete indicator is held back at A; flipping this inside `withAnimation` is
    /// what makes the crossing a crossing.
    @State private var launched: UInt64?
    /// The last flight, kept past its end, because the crossing is earned when the seek lands
    /// and by then the model has nothing left to hand over. Refreshed on every change of the
    /// live span, not just on a new id — a duration republish moves the fractions.
    @State private var retained: SeekSpan?
    /// The flight whose arrival flare is lit. An id rather than a flag so a cancelled sleep can
    /// never put out a flare that belongs to a newer crossing.
    @State private var blooming: UInt64?

    var body: some View {
        ZStack(alignment: .leading) {
            content(ScrubIndicatorState(travelOffset: travelOffset, ghostOpacity: ghostOpacity,
                                        ghostFade: ghostFade, bloom: bloomOpacity))
        }
        .onChange(of: flight, initial: true) { _, flight in if let flight { retained = flight } }
        .task(id: flight?.id) { await land() }
    }

    /// Holds the concrete indicator (and the ghost it is aiming at) at A for the whole flight,
    /// then hands it to the destination in one animated step the moment the seek lands, and lights
    /// and lets go of the arrival flare. Everything before that step is derived, so the frame the
    /// landing arrives on is already drawn at A.
    private func land() async {
        guard preview == nil else { return }
        // A flare belongs to the crossing that lit it. Put out anything still burning before
        // this flight decides what it is, so two landings can't overlap into one long glow.
        if blooming != nil { withAnimation(ScrubTravel.bloomFall) { blooming = nil } }
        // In flight there is nothing to launch: the picture is still at A (or still fetching B),
        // and so is the indicator.
        guard flight == nil, let retained, launched != retained.id else { return }
        // One turn, so the frame holding the indicator at A is drawn and the release has
        // something to animate FROM.
        await Task.yield()
        guard !Task.isCancelled else { return }

        // Reduce Motion gets the positional change with no glide and no flare: there is no
        // travel to arrive from, so a light here would be a light with no motion to explain it.
        // Neither does a flight a new gesture took over before it landed.
        guard !reduceMotion, concrete == nil else { launched = retained.id; return }
        withAnimation(ScrubTravel.curve) { launched = retained.id }
        withAnimation(ScrubTravel.bloomRise) { blooming = retained.id }
        try? await Task.sleep(for: .seconds(ScrubTravel.seconds))
        // Not `Task.isCancelled`: a cancelled sleep still has to hand the flare back, and the
        // id is what keeps this from putting out a NEWER crossing's flare instead of its own.
        guard blooming == retained.id else { return }
        withAnimation(ScrubTravel.bloomFall) { blooming = nil }
    }

    private var parked: SeekSpan? {
        ScrubTravel.parked(flight: flight, retained: retained, launched: launched)
    }

    /// Reduce Motion holds the indicator at A exactly like everything else — the picture is
    /// there, and the ghost is dropped so the parked head is the only marker — and then jumps
    /// it to B on the landing instead of gliding. The static tint band still marks the span.
    ///
    /// A re-scrub landing mid-crossing abandons it rather than continuing: a live gesture
    /// blanks the flight by definition (nothing is in flight until it commits). It abandons AT
    /// A — the gesture's `concrete` is the unlanded flight's own origin, which is the point the
    /// crossing had left — so the indicator drops back to the position the picture is still
    /// showing rather than stranding part-way to a target it never reached. It takes lifting
    /// and re-pressing inside half a second to see it at all.
    private var travelOffset: CGFloat {
        if case .traveling(let progress, _) = preview, let flight {
            return ScrubTravel.offset(flight.delta, width: width, progress: progress)
        }
        guard preview == nil, concrete == nil, let parked else { return 0 }
        return ScrubTravel.parkOffset(parked.delta, width: width)
    }

    /// The ghost is the DESTINATION marker: fully up while a gesture owns the bar, up for the
    /// whole flight (the target is only a promise until the seek lands), held through the first
    /// half of the crossing the landing launches, gone at touchdown.
    ///
    /// Reduce Motion keeps the gesture's ghost — a static marker of where the finger is aiming
    /// carries information, and losing it would leave the split with only one indicator — but
    /// drops the post-commit one: with no crossing to absorb it, a second head standing at B
    /// would just wink out when the seek lands, and the static tint band already says which
    /// stretch is in flight.
    private var ghostOpacity: Double {
        switch preview {
        case .dragging: return 1
        case .traveling(let progress, _): return ScrubTravel.ghostOpacity(atTravel: progress)
        case .sweeping, .reducedMotion: return 0
        case nil:
            if concrete != nil { return 1 }
            guard !reduceMotion else { return 0 }
            return parked == nil ? 0 : 1
        }
    }

    private var ghostFade: Animation? {
        guard preview == nil, !reduceMotion, ghostOpacity == 0 else { return nil }
        return ScrubTravel.dissolve
    }

    /// The flare's strength. A pinned preview samples the same ramp the live rise animates, so
    /// the render and the device agree on what "mid-crossing" looks like; the live path can't
    /// use the ramp directly because it has no per-frame progress to feed it.
    private var bloomOpacity: Double {
        switch preview {
        case .traveling(let progress, _): return ScrubTravel.bloom(atTravel: progress)
        case .dragging, .sweeping, .reducedMotion: return 0
        case nil: return blooming == nil ? 0 : 1
        }
    }
}
