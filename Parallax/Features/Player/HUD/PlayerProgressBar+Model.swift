import SwiftUI
import ParallaxFeatures

extension PlayerProgressBar {
    /// The discrete-step glide for a click step and a double-tap burst: the head springs to its
    /// new ±step target while the bubble's digits roll with it.
    static let stepSpring: Animation = .snappy(duration: 0.25, extraBounce: 0)

    /// Configures the bar from the view model alone — the ONE place the "flight → head +
    /// time labels + bubble" derivation lives, so every scrub reads identically. The caller
    /// brings only PACKAGING (mode, playhead, bubble, scrub handlers); the driver (finger drag
    /// vs double-tap vs remote) declares its seek to the model and reads the result back here. Lives in an extension so `PlayerProgressBar`'s value-only
    /// memberwise init — what the previews and tests use — is preserved.
    /// Both indicators are the view model's to declare, not the caller's: a `.previewing`
    /// flight means a gesture owns the bar, so the VIRTUAL position (ghost + bubble + readout)
    /// is where the gesture is aiming and the CONCRETE one — the position the picture is held
    /// on, the scrub's entry pause froze it there — keeps the played fill honest. Every scrub
    /// reads the same flight, so the bar can't drift from what "the video is actually at X"
    /// means, and the split can't outlive the gesture that opened it.
    init(vm: PlayerViewModel, metrics: PlayerMetrics,
         mode: Mode, playhead: Playhead = .dot, showsBubble: Bool,
         scrubDigitRoll: Animation? = nil,
         onScrubChanged: ((Double) -> Void)? = nil,
         onScrubEnded: ((Double) -> Void)? = nil,
         reportsPullExclusion: Bool = true,
         suspendPullExclusion: Bool = false) {
        // Incomplete media plays with an `.indefinite` duration that never resolves. Without a
        // known runtime there's no scrubbable timeline: the readout carries the live position
        // alone, and the bar renders its indeterminate dim-track form with no fraction, bubble or
        // scrub handlers.
        let known = vm.hasKnownDuration
        let previewing = vm.flight?.stage == .previewing
        let readout = vm.timeReadout
        self.init(
            metrics: metrics, mode: mode, playhead: playhead, indeterminate: !known,
            played: known ? vm.virtualFraction : 0,
            concrete: previewing && known ? vm.concreteFraction : nil,
            buffered: known ? vm.bufferedFraction : nil,
            // Every scrub surface gets the pulse from the one place the readout is derived.
            // The flight itself is the newest-wins gate: a gesture supersedes what it
            // interrupts, and a `.previewing` stage publishes no span at all.
            flight: known ? vm.seekSpan : nil,
            elapsed: readout.elapsed,
            remaining: readout.remaining,
            elapsedSeconds: readout.elapsedSeconds, remainingSeconds: readout.remainingSeconds,
            chapters: known ? vm.chapterFractions : [],
            emptyStretches: known ? vm.emptyStretchFractions : [],
            bubble: showsBubble ? readout.bubbleTime.map {
                ScrubBubble(time: $0, chapter: readout.bubbleChapter, preview: vm.scrubPreview)
            } : nil,
            onScrubChanged: known ? onScrubChanged : nil,
            onScrubEnded: known ? onScrubEnded : nil,
            scrubDigitRoll: scrubDigitRoll,
            reportsPullExclusion: reportsPullExclusion,
            suspendPullExclusion: suspendPullExclusion
        )
    }
}
