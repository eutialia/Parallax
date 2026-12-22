import ParallaxFeatures
import SwiftUI

/// The concrete indicator's landing journey: the constants, and the pure geometry both the
/// live animation and its diagnostic preview resolve against.
///
/// The model this serves: while a finger (or a tvOS swipe) previews a seek, the bar carries
/// TWO indicators — the CONCRETE one, on the position the picture is actually showing, and a
/// VIRTUAL ghost of it riding the gesture. Committing moves NEITHER: the ghost holds the
/// promised target at B and the concrete one stays at A, because the picture is still there —
/// still paused, still fetching. When the seek LANDS the concrete one travels to where the
/// ghost stands and the ghost dissolves into it, so the jump is something the eye follows
/// rather than something it has to reconstruct from a teleport.
enum ScrubTravel {
    /// One glint traversal of the delta, end to end — a fixed DURATION, not a fixed speed, so
    /// the sweep always reads as one traversal of *this* jump however wide it is. Slow enough
    /// to read as deliberate travel rather than a strobe, quick enough that a two-second remote
    /// seek shows two passes.
    static let sweepSeconds: TimeInterval = 0.95
    /// One A→B crossing by the concrete indicator, end to end. A fixed DURATION for the same
    /// reason `sweepSeconds` is one: a landing is a single event, and it
    /// should read as a single traversal whether it jumped a minute or two hours — a
    /// speed-based glide would spend seconds crawling across a long seek.
    ///
    /// Deliberately SHORTER than one comet sweep. The comet is the travel's trail, so the dot
    /// has to arrive while the sweep is still crossing; at parity (and worse, longer) the
    /// comet would run ahead of the thing it is supposed to be following.
    static let seconds: TimeInterval = sweepSeconds * 0.42

    static let curve: Animation = .scrubTravel(duration: seconds)

    /// The ghost dissolves as the concrete indicator ARRIVES, not as it departs. The virtual
    /// indicator is the DESTINATION marker: dropping it at departure would leave the dot
    /// crossing toward nothing, and the whole point of the travel is that the eye has
    /// somewhere to look. Holding it to touchdown makes the handoff read as the solid
    /// indicator absorbing the ghost it was aiming at.
    static let dissolveDelay: TimeInterval = seconds * 0.5
    static let dissolveSeconds: TimeInterval = seconds * 0.5
    /// `easeIn` on a fade-OUT keeps the ghost legible through the crossing and takes it away
    /// quickly at the end, so the two never sit on top of each other as a double image.
    static let dissolve: Animation = .easeIn(duration: dissolveSeconds).delay(dissolveDelay)

    /// Where in the crossing the arrival flare starts to swell. Late on purpose: a bloom that
    /// rises from departure would read as the indicator being lit for the whole journey, when
    /// what it has to say is "it landed HERE".
    static let bloomOnset = 0.7
    /// How long the flare takes to go out once it has peaked. Longer than its rise — light
    /// decays, it doesn't switch off.
    static let bloomFadeSeconds: TimeInterval = seconds * 0.65
    static let bloomRise: Animation =
        .easeOut(duration: seconds * (1 - bloomOnset)).delay(seconds * bloomOnset)
    static let bloomFall: Animation = .easeOut(duration: bloomFadeSeconds)

    /// How long a bar has to stay mounted after the flight ends for the landing to play out: the
    /// crossing itself plus the flare's decay. `PlayerView` keeps the floor's landing bar up this
    /// long; the model has already dropped the flight by then.
    static let landingSeconds: TimeInterval = seconds + bloomFadeSeconds

    /// The flare's strength at a travel `progress` — the same ramp `bloomRise` runs, as a pure
    /// function so a static render can catch it mid-swell. Zero for the whole approach, full at
    /// touchdown; the decay afterwards is the live animation's business, not the crossing's.
    static func bloom(atTravel progress: Double) -> Double {
        let p = progress.unitClamped
        guard p > bloomOnset else { return 0 }
        return (p - bloomOnset) / (1 - bloomOnset)
    }

    /// The span the concrete indicator is parked on — drawn at A while the bar already draws B —
    /// or nil once it is free to sit at B. In flight it is the live span; after the flight ends it
    /// is the bar's retained copy, until its crossing has launched.
    static func parked(flight: SeekSpan?, retained: SeekSpan?, launched: UInt64?) -> SeekSpan? {
        guard let span = flight ?? retained, launched != span.id else { return nil }
        return span
    }

    /// The displacement that puts the concrete indicator back at A while the bar is already
    /// drawing B. The travel is expressed as an OFFSET that animates to zero rather than as a
    /// mirrored position, and that is the load-bearing choice: at rest the offset is exactly
    /// zero, so the bar's position expression stays a pure function of its inputs and the
    /// caller's own position animation (the mini bar's click-seek spring, the tvOS 1:1 pin)
    /// keeps owning the playhead.
    static func parkOffset(_ delta: SeekDelta, width: CGFloat) -> CGFloat {
        CGFloat(delta.from - delta.to) * width
    }

    /// The offset at a given travel `progress` (0 = still at A, 1 = arrived at B). The
    /// preview hook's only arithmetic.
    static func offset(_ delta: SeekDelta, width: CGFloat, progress: Double) -> CGFloat {
        parkOffset(delta, width: width) * (1 - progress.unitClamped)
    }

    /// The ghost's opacity at a travel `progress` — the same hold-then-fade the live
    /// animation runs, sampled so a static render can show the crossing mid-flight.
    static func ghostOpacity(atTravel progress: Double) -> Double {
        guard dissolveSeconds > 0 else { return 0 }
        let elapsed = progress.unitClamped * seconds
        return 1 - ((elapsed - dissolveDelay) / dissolveSeconds).unitClamped
    }

    /// The fade in and out. Also the grace the fade-out gets before the last delta is dropped.
    static let fadeSeconds: TimeInterval = 0.22
    static let pulseFade: Animation = .easeInOut(duration: fadeSeconds)

    /// One breath per comet sweep, so the two readings of "still landing" — the pass and the
    /// swell — are the same clock rather than two rhythms beating against each other. Shallow
    /// on purpose: this plays under the scrub bubble and must never pull the eye off it.
    static func breath(atPhase phase: Double) -> Double {
        0.05 + 0.05 * (1 - cos(2 * .pi * phase)) / 2
    }

    /// Narrower than this there is nothing to sweep: a few points of tint beside the handle read as
    /// a fault, not as a stretch of time.
    static func minimumSpan(unit: CGFloat) -> CGFloat { 5 * unit }

    /// The comet covers a third of the span, and stays wide enough to see on a short one.
    static func cometWidth(span: CGFloat, unit: CGFloat) -> CGFloat {
        max(34 * unit, span * 0.3)
    }
}

/// The double-tap seek flash (`PlayerSeekFlash`), drawn frame by frame from these curves.
enum SeekFlashMotion {
    /// One march cycle, and the time after the last tap at which the owner clears the flash. The
    /// fade-out runs inside it.
    static let duration: TimeInterval = PlayerTouchChrome.burstDuration / .seconds(1)
    /// The moment Reduce Motion holds instead of playing: the flash fully up.
    static let held = 0.3 * duration

    /// Dome + content visibility: rise once at the burst's start, hold while taps
    /// keep landing, fall in the tail after the LAST tap — so a repeat tap extends
    /// the flash instead of blinking it back to frame zero. The bar riding the
    /// bottom fades on the same curve (see `PlayerControlsView.bar`).
    static func envelope(sinceBurstStart: TimeInterval, sinceLastTap: TimeInterval) -> Double {
        let risen = min(sinceBurstStart / (0.15 * duration), 1)
        let fallStart = 0.6 * duration
        let left = sinceLastTap < fallStart
            ? 1
            : max(0, 1 - (sinceLastTap - fallStart) / (0.4 * duration))
        // Eased at both ends: it arrives fast and settles, and it lingers before it goes.
        return min(1 - (1 - risen) * (1 - risen), left * left)
    }

    /// The staggered scale/brighten march (0.12s steps in the design), looping every
    /// `duration` for as long as the burst keeps the flash alive — the prototype's
    /// infinite `scr-chev` cycle, not a per-tap one-shot.
    static func chevronPulse(sinceStart: TimeInterval, order: Int) -> Double {
        let offset = sinceStart - 0.12 * Double(order)
        guard offset > 0 else { return 0 }
        let x = (offset / duration).truncatingRemainder(dividingBy: 1)
        if x < 0.22 { return x / 0.22 }
        if x < 0.55 { return 1 - (x - 0.22) / 0.33 }
        return 0
    }

    /// The tap ripple blooms 0→26× its base with an ease-out, gone by 60%.
    static func rippleScale(_ p: Double) -> Double {
        let x = min(p / 0.6, 1)
        // Never exactly zero: a zero scale has no inverse, and SwiftUI logs it.
        return max(26 * (1 - (1 - x) * (1 - x)), 0.001)
    }

    static func rippleOpacity(_ p: Double) -> Double {
        0.22 * max(0, 1 - p / 0.6)
    }
}

/// How a text too long for its place runs past (`MarqueeText`).
struct MarqueePace {
    let startDelay: TimeInterval
    let pointsPerSecond: CGFloat

    /// A row that stays.
    static let row = MarqueePace(startDelay: 1.5, pointsPerSecond: 30)
    /// The Next Episode button, gone after five seconds: it starts sooner and runs faster, so a
    /// long title's end is reached.
    static let prompt = MarqueePace(startDelay: 0.75, pointsPerSecond: 45)

    /// Between the end of the text and its next copy, wide enough to read as a loop.
    static let gap: CGFloat = 56
    /// Letters fade in and out at the edges instead of being cut.
    static let edgeFade: CGFloat = 12
}

enum PlayerFade {
    /// Apple TV's paused glyph coming and going.
    static let paused: TimeInterval = 0.28
    /// The last frame of one stream giving way to the first of the next.
    static let frozenFrame: TimeInterval = 0.25
    /// The share of a menu's growth, next to its chip, over which its glass fades: the chip's own
    /// glass is a different material, and the two swap under this fade.
    static let menuGlass = 0.25
}

/// How long the player waits before something it shows changes.
enum PlayerWait {
    /// The play glyph stays this long after a resume: enough to read the change, short enough to
    /// feel like an answer.
    static let resumeGlyph: Duration = .milliseconds(450)
    /// A seek inside what is already loaded lands sooner than this, and gets no pulse.
    static let seekPulse: Duration = .milliseconds(220)
    /// The bar outlives the HUD's fade by this much, so a second tap finds it still there.
    static let hiddenBar: Duration = .milliseconds(400)
    /// A turn of the screen has landed by now, or was dropped and is asked for again.
    static let rotation: Duration = .milliseconds(600)
}

/// How far and how fast a finger goes before the player answers.
enum PlayerDrag {
    /// Short of this a touch is still a tap.
    static let slop: CGFloat = 24
    /// The same on the bar, where a drag seeks.
    static let scrubSlop: CGFloat = 9
    /// Down this far closes the shelf.
    static let closesShelf: CGFloat = 40
    /// Down this far closes the player: more than a flick.
    static let closesPlayer: CGFloat = 220
    /// A fast pull closes it sooner.
    static let fling: CGFloat = 100
    static let flingSpeed: CGFloat = 1600
    /// How much more down than sideways a pull has to go to move the player at all.
    static let steepness: CGFloat = 1.2
    /// The top of the screen belongs to the system: Control Center and notifications.
    static let systemEdge: CGFloat = 44
    /// The fastest a released player may start back, just under its spring's own frequency
    /// (2π / duration). Faster, and it crosses its resting place.
    static let returnSpeed: CGFloat = 15
}

/// A swipe on Apple TV's remote.
enum RemoteDrag {
    /// Before a swipe has a direction.
    static let slop: CGFloat = 8
    /// The share of the video one point crosses at `referenceSpeed`. Tuned on device.
    static let progressPerPoint = 0.00005

    /// A slow swipe seeks finely and a flick covers ground, like a pointer:
    /// - lower `referenceSpeed` and it starts to speed up sooner
    /// - raise `slowest` if slow swipes feel sluggish, `fastest` for longer flicks
    /// - raise `curve` to set slow and fast further apart
    static func gain(pointsPerSecond speed: Double) -> Double {
        let referenceSpeed = 800.0
        let slowest = 0.2
        let fastest = 3.0
        let curve = 1.5
        return min(fastest, max(slowest, pow(speed / referenceSpeed, curve)))
    }
}

/// The loading ring's arc (`PlayerScrimRing`): it grows head first, shrinks tail first, and the
/// whole ring turns.
///
/// The design's own keyframes grow the arc, HOLD it, then snap back at the loop, which throws one
/// end 172° round the circle every cycle ("the tail skips half of the circle to where the head
/// is", rejected on device). Here the second half shrinks it instead, so both ends only ever move
/// forward: `PlayerScrimRingProperties` holds that.
enum LoadingArc {
    nonisolated static let turnSeconds: TimeInterval = 1.55
    nonisolated static let cycleSeconds: TimeInterval = 1.4
    /// The arc at its shortest and longest, as shares of the circle: 2 and 132 units of the
    /// design's 271.7-unit circumference.
    private nonisolated static let shortest = 2.0 / 271.7
    private nonisolated static let longest = 132.0 / 271.7
    /// Under Reduce Motion: a quarter arc from the top, at rest.
    static let restingSweep = 0.25
    static let restingTurn = Angle.twelveOClock

    /// The share of the circle the arc covers.
    nonisolated static func sweep(_ t: TimeInterval) -> Double {
        let phase = phase(t)
        return phase < 0.5
            ? shortest + (longest - shortest) * eased(phase / 0.5)
            : longest - (longest - shortest) * eased((phase - 0.5) / 0.5)
    }

    /// Degrees to the arc's TAIL; the head is the tail plus `sweep`. While the arc grows the tail
    /// rests, and while it shrinks the tail travels as far as the head did, so each cycle ends
    /// `longest - shortest` further round and the next one picks up there.
    nonisolated static func rotation(_ t: TimeInterval) -> Double {
        let spin = t.truncatingRemainder(dividingBy: turnSeconds) / turnSeconds
        let phase = phase(t)
        let chase = phase < 0.5 ? 0 : (longest - shortest) * eased((phase - 0.5) / 0.5)
        return (spin + chase + (longest - shortest) * cycles(t).rounded(.down))
            .truncatingRemainder(dividingBy: 1) * 360
    }

    /// The phase and the completed cycles come from this one division: a remainder taken
    /// separately disagrees with it a hair below a seam, and the arc then flashes half a turn.
    private nonisolated static func cycles(_ t: TimeInterval) -> Double { t / cycleSeconds }
    private nonisolated static func phase(_ t: TimeInterval) -> Double { cycles(t) - cycles(t).rounded(.down) }
    /// Smoothstep, close to an ease in and out.
    private nonisolated static func eased(_ x: Double) -> Double { x * x * (3 - 2 * x) }
}
