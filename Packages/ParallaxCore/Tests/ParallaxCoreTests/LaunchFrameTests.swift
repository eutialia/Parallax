import Foundation
import ParallaxCore
import Testing

// The design handoff's keyframes, pinned as the spec states them. Curve outputs are computed
// from the handoff's tables with independent formula literals, not by calling the
// implementation's easings, so a porting slip in either layer fails. Structural values
// (separations, radii, clock phases) reference the named production constant, so a token
// rename can't quietly diverge from the spec.

@Suite("LaunchFrame")
struct LaunchFrameTests {
    private let iconSep = LaunchStageMetrics.iconSeparation

    @Test("opens exactly on the icon: t = 0")
    func openingPose() {
        let f = LaunchFrame.evaluate(storyTime: 0)
        #expect(f.pairOffset == SIMD2(iconSep, 0))
        #expect(f.wobble == LaunchStageMetrics.baseWobble)
        #expect(f.turns == 1.06)
        #expect(f.ringBlur == 8)
        #expect(abs(f.ringScale - 0.92) < 1e-12)
        #expect(f.colorMix == 0)
        #expect(f.chromaOpacity == 0)   // rings fade in from nothing
        #expect(f.mergedOpacity == 0)
        #expect(f.clipRadius == 0)
        #expect(f.homeOpacity == 0)
        #expect(f.twistDegrees == 0)
        #expect(f.flowPhase == 0)
    }

    @Test("parallax twist peak: t = 1.34")
    func twistPeak() {
        let f = LaunchFrame.evaluate(storyTime: 1.34)
        #expect(abs(f.pairOffset.x - (iconSep + 9)) < 1e-12)
        #expect(abs(f.twistDegrees - 5) < 1e-12)
    }

    @Test("merge: color resolves before the lines register")
    func mergeOrder() {
        // At 1.9 the color is already mono and the roughness is gone…
        let atMergeStart = LaunchFrame.evaluate(storyTime: 1.9)
        #expect(abs(atMergeStart.colorMix) < 1e-12)
        #expect(abs(atMergeStart.wobble) < 1e-12)
        #expect(abs(atMergeStart.turns - 1.0) < 1e-12)
        // …and the merged ring only exists from 2.06.
        #expect(LaunchFrame.evaluate(storyTime: 1.92).mergedOpacity == 0)
        #expect(abs(LaunchFrame.evaluate(storyTime: 2.06).mergedOpacity - 1) < 1e-12)
        #expect(LaunchFrame.evaluate(storyTime: 2.06).pairOffset.x == 0)
    }

    @Test("focus-snap overshoot: t = 1.98")
    func focusSnap() {
        let f = LaunchFrame.evaluate(storyTime: 1.98)
        #expect(abs(f.ringScale - 1.05) < 1e-12)
        #expect(abs(f.flashOpacity - 0.55) < 1e-12)
        #expect(abs(f.flashScale - 0.9) < 1e-12)
    }

    /// Focus IS the sync story: the pair renders soft for as long as there are two lines,
    /// fading continuously from the open, and the image locks sharp at exactly t = 1.9 —
    /// the registration instant (sep → 0) — so the merge flash reads as a focus snap.
    @Test("blur fades across the whole two-line act and locks sharp at registration")
    func blurFocusStory() {
        #expect(LaunchFrame.evaluate(storyTime: 0).ringBlur == 8)

        // Mid-fade on the 0 → 0.9 in-out leg (8 → 4.5); u = 0.5 → eased 0.5.
        #expect(abs(LaunchFrame.evaluate(storyTime: 0.45).ringBlur - 6.25) < 1e-12)
        // Still visibly soft where the hold pins.
        #expect(abs(LaunchFrame.evaluate(storyTime: LaunchClock.holdStart).ringBlur - 4.5) < 1e-12)

        // The hold breathes the blur (focus hunting): identity at the cycle
        // boundary so breaths loop seamlessly from the track value, deepest
        // mid-breath — 4.5 × (1 + 0.14 × 0.8 × pulse).
        let entry = LaunchFrame.evaluate(storyTime: LaunchClock.holdStart, holdPhase: 0)
        #expect(abs(entry.ringBlur - 4.5) < 1e-12)
        let deepest = LaunchFrame.evaluate(storyTime: LaunchClock.holdStart, holdPhase: 0.5)
        #expect(abs(deepest.ringBlur - 4.5 * (1 + 0.14 * 0.8)) < 1e-12)

        // Post-release the fade resumes: mid on the 0.9 → 1.9 ease-out leg,
        // u = 0.5 → 1 − 0.5³ = 0.875 eased → 4.5 × 0.125.
        #expect(abs(LaunchFrame.evaluate(storyTime: 1.4).ringBlur - 0.5625) < 1e-12)

        // Sharp AT registration — one line, one focus — through the merge,
        // until the motion-blur exit tail.
        #expect(LaunchFrame.evaluate(storyTime: 1.9).ringBlur == 0)
        #expect(LaunchFrame.evaluate(storyTime: 2.0).ringBlur == 0)
        #expect(LaunchFrame.evaluate(storyTime: 2.55).ringBlur == 0)
        #expect(abs(LaunchFrame.evaluate(storyTime: 3.2).ringBlur - 7) < 1e-12)
    }

    @Test("iris stays sealed through the merge, then opens on a distributed in-out")
    func irisGating() {
        #expect(LaunchFrame.evaluate(storyTime: 2.0).clipRadius == 0)
        #expect(LaunchFrame.evaluate(storyTime: 2.42).clipRadius == 0)

        // t = 2.8 sits inside the 2.42 → 3.2 in-out ramp, in its first half (4u³); the value
        // is deterministic, so pin it rather than merely asserting "bigger than sealed".
        let u = (2.8 - 2.42) / (3.2 - 2.42)
        let expectedScale = 1 + (LaunchStageMetrics.specIrisTargetScale - 1) * (4 * u * u * u)
        let opening = LaunchFrame.evaluate(storyTime: 2.8)
        #expect(abs(opening.clipRadius - LaunchStageMetrics.irisInnerRadius * expectedScale) < 1e-9)
        #expect(opening.clipRadius > LaunchStageMetrics.irisInnerRadius)

        // The point of dropping `.inExpo`: half the aperture is delivered by the segment's
        // midpoint instead of ~3% of it, so the open reads as travel rather than a whip.
        let midpoint = LaunchFrame.evaluate(storyTime: (2.42 + 3.2) / 2)
        let halfway = 1 + (LaunchStageMetrics.specIrisTargetScale - 1) * 0.5
        #expect(abs(midpoint.clipRadius - LaunchStageMetrics.irisInnerRadius * halfway) < 1e-9)

        // The ramp starts early enough to overlap the lid's fade (homeOp, 2.58 → 2.72),
        // so the lid dissolves over a hole that's already travelling.
        #expect(LaunchFrame.evaluate(storyTime: 2.58).clipRadius > LaunchStageMetrics.irisInnerRadius)

        let f = LaunchFrame.evaluate(storyTime: LaunchClock.activeEnd)
        // End scale is the spec's end/target ratio applied to the inner radius.
        let endRadius = LaunchStageMetrics.irisInnerRadius * LaunchStageMetrics.specIrisEndScale
        #expect(abs(f.clipRadius - endRadius) < 1e-9)
        #expect(f.ringBlur == 12)
        #expect(f.homeOpacity == 1)
        #expect(f.chromaOpacity == 0)
        #expect(f.mergedOpacity == 0)
    }

    @Test("a stage-adapted iris target scales the end radius with it")
    func irisFollowsTheAdaptedTarget() {
        let adapted = 6.0
        let f = LaunchFrame.evaluate(storyTime: LaunchClock.activeEnd, irisTargetScale: adapted)
        let ratio = LaunchStageMetrics.specIrisEndScale / LaunchStageMetrics.specIrisTargetScale
        #expect(abs(f.clipRadius - LaunchStageMetrics.irisInnerRadius * adapted * ratio) < 1e-9)
    }

    @Test("hold: eddy flow at phase 0 matches the hold-start pose (seamless entry)")
    func holdEntryIsSeamless() {
        let held = LaunchFrame.evaluate(storyTime: LaunchClock.holdStart, holdPhase: 0)
        let track = LaunchFrame.evaluate(storyTime: LaunchClock.holdStart)
        #expect(abs(held.pairOffset.x - iconSep) < 1e-12)
        #expect(abs(held.pairOffset.y) < 1e-12)
        #expect(abs(held.twistDegrees) < 1e-12)
        #expect(abs(held.wobble - LaunchStageMetrics.baseWobble) < 1e-12)
        #expect(abs(held.ringScale - track.ringScale) < 1e-12)
    }

    @Test("hold: mid-breath eddy values")
    func holdMidBreath() {
        let k = LaunchClock.flowAmplitude
        let f = LaunchFrame.evaluate(storyTime: LaunchClock.holdStart, holdPhase: 0.5)   // ph = π
        #expect(f.colorMix == 1)                                        // forced chromatic
        #expect(abs(f.pairOffset.x - iconSep * 0.7) < 1e-9)             // 0.85 − 0.15
        #expect(abs(f.pairOffset.y) < 1e-9)                             // sin π
        #expect(abs(f.twistDegrees) < 1e-9)
        #expect(abs(f.wobble - (LaunchStageMetrics.baseWobble + 0.014 * k)) < 1e-9)   // pulse = 1
        #expect(abs(f.ringScale - 1.012) < 1e-9)
        #expect(abs(f.flowPhase - .pi) < 1e-9)
        // The merged ring's basis ignores the flow.
        #expect(f.trackWobble == LaunchFrame.evaluate(storyTime: LaunchClock.holdStart).trackWobble)
    }

    @Test("quarter-breath drift: ph = π/2")
    func holdQuarterBreath() {
        let f = LaunchFrame.evaluate(storyTime: LaunchClock.holdStart, holdPhase: 0.25)
        #expect(abs(f.pairOffset.x - iconSep * 0.85) < 1e-9)
        #expect(abs(f.pairOffset.y - iconSep * 0.08) < 1e-9)
        #expect(abs(f.twistDegrees - 1.6 * LaunchClock.flowAmplitude) < 1e-9)
    }

    /// Every term of the eddy is periodic in the phase, which is what lets the hold loop
    /// indefinitely without a visible seam at the cycle boundary.
    @Test("hold: phase 1 reproduces phase 0 exactly")
    func holdLoopsSeamlessly() {
        let start = LaunchFrame.evaluate(storyTime: LaunchClock.holdStart, holdPhase: 0)
        let wrapped = LaunchFrame.evaluate(storyTime: LaunchClock.holdStart, holdPhase: 1)
        #expect(abs(start.pairOffset.x - wrapped.pairOffset.x) < 1e-9)
        #expect(abs(start.pairOffset.y - wrapped.pairOffset.y) < 1e-9)
        #expect(abs(start.twistDegrees - wrapped.twistDegrees) < 1e-9)
        #expect(abs(start.wobble - wrapped.wobble) < 1e-9)
        #expect(abs(start.ringScale - wrapped.ringScale) < 1e-9)
    }
}

@Suite("LaunchClock")
struct LaunchClockTests {
    /// The two rates are the ONLY place the animation's pace is set, so pin what they buy in
    /// real time — a retune that changes these figures is a design decision, not a refactor.
    @Test("the rates give the spec's real-time lengths")
    func realDurations() {
        #expect(abs(LaunchClock.holdStart / LaunchClock.speed - 0.9) < 1e-12)                 // icon-open
        #expect(abs(LaunchClock.breathLength / LaunchClock.speed - 1.5) < 1e-12)             // one breath
        #expect(abs((LaunchClock.activeEnd - LaunchClock.holdStart)
                    / LaunchClock.revealSpeed - 1.7) < 1e-12)                                // release → revealed
        #expect(abs(LaunchClock.settleRealDuration - 0.48) < 1e-12)
        #expect(LaunchClock.settleStart < LaunchClock.settleEnd)
        #expect(LaunchClock.settleEnd <= LaunchClock.activeEnd)
    }
}
