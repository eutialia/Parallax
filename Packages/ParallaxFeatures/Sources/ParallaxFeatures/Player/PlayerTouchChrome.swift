import Foundation

/// An outer third of the touch surface — the double-tap seek zones. The middle third is no zone.
nonisolated public enum PlayerSeekDirection: Hashable, Sendable {
    case backward, forward
}

/// A double-tap seek burst: the dome, its chevrons and "N seconds", and the scrub bar riding it.
public struct PlayerSeekBurst: Equatable, Sendable {
    public let direction: PlayerSeekDirection
    /// The label: every step in one direction adds to it, a reversal starts over.
    public let seconds: Int
    public let tapPoint: CGPoint
    /// Bumped per tap, so the dome re-fires its ripple.
    public let trigger: Int
    /// The burst clock the bar fades on, matching the dome's own: reset by a reversal (a new
    /// dome), held across same-direction taps.
    public let burstStart: Date
    public let lastTap: Date

    /// "20 seconds", under the dome.
    public var label: String { "\(seconds) seconds" }
    public var accessibilityLabel: String {
        "\(direction == .forward ? "Skipped forward" : "Skipped back") \(seconds) seconds"
    }
}

/// The touch player's chrome: whether it shows, what the user is doing inside it, the drag-scrub
/// and the double-tap seek burst. Owned by the player surface, which derives the system chrome
/// from it and mounts the controls that drive it. Every input is a method returning the side
/// effects for the view to run in order; the view keeps the gesture geometry, the timers and
/// the engine calls.
public struct PlayerTouchChrome: Equatable, Sendable {
    /// The drag-scrub: a finger on the bar, then the commit it hands off, which outlives the
    /// finger. Each drag mints a generation, so a slow commit can't end a newer drag's scrub.
    enum Scrub: Equatable, Sendable {
        case idle
        case dragging(generation: Int)
        case committing(generation: Int)
    }

    private struct Tap: Equatable, Sendable {
        let date: Date
        let zone: PlayerSeekDirection?
    }

    /// How long the chrome stays up after the last interaction.
    static let autoHideDelay: Duration = .seconds(3)
    /// A tap in an outer third within this of a previous tap in the SAME third is the second tap
    /// of a pair. The standard iOS double-tap gap — long enough to pair a relaxed double-tap,
    /// short enough that a lone edge tap's toggle reads as instant.
    static let doubleTapWindow: TimeInterval = 0.3
    /// How long a burst's dome and bar stay after its last tap: one march of the dome.
    public static let burstDuration: Duration = .milliseconds(900)

    /// The outer third `x` falls in on a surface `width` wide; nil for the middle third.
    static func zone(at x: Double, width: Double) -> PlayerSeekDirection? {
        guard width > 0 else { return nil }
        if x < width / 3 { return .backward }
        if x > width * 2 / 3 { return .forward }
        return nil
    }

    /// A hidden chrome has no menu open: every hide closes them in the same step, since the chips
    /// that anchor a panel go with the chrome and an open menu would lock the user out of it.
    private(set) var visible = true
    private(set) var interaction = PlayerHUDInteraction()
    private(set) var scrub = Scrub.idle
    private(set) var burst: PlayerSeekBurst?
    private var lastTap: Tap?
    private var lastGeneration = 0

    init() {}

    /// A finger is on the bar: the chrome collapses into the lone bar over a held frame.
    var dragScrubbing: Bool {
        if case .dragging = scrub { true } else { false }
    }
    /// A drag-scrub's finger or its commit is live; the centre transport stays out until the seek
    /// lands, so the paused glyph can't flash before the seek's buffering scrim.
    public var scrubInFlight: Bool { scrub != .idle }

    /// The status bar hides with the chrome, and under a drag-scrub, whose lone bar reads as a
    /// clean screen.
    var statusBarHidden: Bool { !visible || dragScrubbing }
    /// The home indicator follows the same rule as the status bar.
    var systemOverlaysVisible: Bool { !statusBarHidden }
    /// The pull stands down while a panel owns the screen (a drag inside a list must not drag the
    /// player) and while a finger holds the scrub bar.
    var pullToDismissEnabled: Bool { !interaction.menuOpen && !dragScrubbing }
    /// The segment button yields the bottom edge to the drag-scrub's lone bar and to an open shelf,
    /// which lifts the chips into its spot.
    var segmentPromptEnabled: Bool { !dragScrubbing && interaction.shelf == nil }

    /// No auto-hide while a panel is open, a finger holds the bar (hiding mid-drag would unmount
    /// the gesture's view and strand the engine held), a pull-to-dismiss drag is live (hiding
    /// collapses the status-bar inset and shears the top bar off the moving card), or playback is
    /// paused — a paused frame with vanishing chrome reads as a dead player.
    func autoHideEligible(pullDragging: Bool, desiredPlaying: Bool) -> Bool {
        !interaction.menuOpen && !dragScrubbing && !pullDragging && desiredPlaying
    }

    /// The burst draws only over a hidden chrome and a player that accepts commands — the full
    /// HUD's scrubber sits at the burst bar's exact rect, so the two never show together.
    func showsBurst(playbackReady: Bool) -> Bool {
        burst != nil && playbackReady && !visible
    }

    // MARK: Inputs

    /// The auto-hide timer ran out. A timer that outlived a panel opening or a finger taking the
    /// bar does nothing.
    mutating func autoHideFired() {
        guard !interaction.menuOpen, !dragScrubbing else { return }
        hide()
    }

    /// Open a track panel, as a fresh open of it (see `PlayerPanel`). The chrome comes up under
    /// it and stays.
    mutating func openPanel(_ kind: PlayerTrackMenuKind) -> [PlayerTouchEffect] {
        visible = true
        interaction.panel = PlayerPanel(kind: kind)
        return [.cancelHide]
    }

    /// Open the shelf on `tab`, closing any panel. An open shelf holds the chrome up.
    mutating func openShelf(_ tab: PlayerShelfTab) {
        interaction.panel = nil
        interaction.shelf = tab
    }

    mutating func closeShelf() -> [PlayerTouchEffect] {
        guard interaction.shelf != nil else { return [] }
        interaction.shelf = nil
        return interaction.menuOpen ? [] : [.rearmHide]
    }

    mutating func closePanel() -> [PlayerTouchEffect] {
        guard interaction.panel != nil else { return [] }
        interaction.panel = nil
        return interaction.menuOpen ? [] : [.rearmHide]
    }

    /// The debug sheet opened or closed, from its chip, its own button or a system dismissal.
    mutating func debugSheetChanged(open: Bool) -> [PlayerTouchEffect] {
        guard interaction.debugOpen != open else { return [] }
        interaction.debugOpen = open
        if open {
            visible = true
            return [.cancelHide]
        }
        return interaction.menuOpen ? [] : [.rearmHide]
    }

    /// Any interaction with the chrome: bring it back and restart the auto-hide.
    mutating func reveal() -> [PlayerTouchEffect] {
        visible = true
        return [.rearmHide]
    }

    /// One tap-up on the surface. With the shelf open, a tap outside it closes it and does nothing
    /// else: it is not a toggle, and it pairs with no later tap into a double-tap seek. Otherwise
    /// every tap toggles the chrome the instant it lands — except the
    /// second tap of a pair in one outer third, which HIDES the chrome and starts a ±10s burst, so
    /// the dome and its bar take over a clean surface. While a burst shows, every tap belongs to
    /// it: an outer third steps it, the middle third does nothing, so a stray tap can't raise the
    /// HUD over the affordance. A burst that is not showing takes no taps. The middle third never
    /// seeks; a player that can't seek just toggles.
    mutating func tap(zone: PlayerSeekDirection?, at point: CGPoint, now: Date,
                             playbackReady: Bool, durationKnown: Bool) -> [PlayerTouchEffect] {
        if interaction.shelf != nil {
            lastTap = nil
            return closeShelf()
        }
        // A middle-third tap records a nil zone, so it can never pair with a later outer tap.
        let paired = lastTap.flatMap { now.timeIntervalSince($0.date) < Self.doubleTapWindow ? $0.zone : nil }
        lastTap = Tap(date: now, zone: zone)
        let canSeek = playbackReady && durationKnown

        if showsBurst(playbackReady: playbackReady) {
            guard let zone, canSeek else { return [] }
            return seekStep(zone, at: point, now: now)
        }
        guard let zone, canSeek else { return toggle() }
        guard paired == zone else { return toggle() }
        // A first tap that raised the HUD is dropped by this hide; one that lowered it stays down.
        if !dragScrubbing { hide() }
        return seekStep(zone, at: point, now: now)
    }

    /// Show or hide the chrome. An open menu closes instead, leaving the chrome up. A second
    /// finger's tap never yanks the chrome out from under a drag-scrub — unmounting the bar would
    /// kill the gesture with the frame held.
    mutating func toggle() -> [PlayerTouchEffect] {
        guard !dragScrubbing else { return [] }
        if interaction.menuOpen {
            interaction = PlayerHUDInteraction()
            visible = true
            return [.rearmHide]
        }
        if visible {
            hide()
            return []
        }
        visible = true
        return [.rearmHide]
    }

    /// A drag on the bar moved. The first move enters the scrub: the auto-hide stops, a queued
    /// burst is dropped (its commit would drag playback back to a stale target) and the picture
    /// is held on the preview frame — the transport intent is untouched.
    mutating func scrubDragChanged() -> [PlayerTouchEffect] {
        guard !dragScrubbing else { return [] }
        lastGeneration += 1
        scrub = .dragging(generation: lastGeneration)
        burst = nil
        return [.cancelHide, .dropPendingSeek, .cancelBurstDismissal, .beginScrubHold]
    }

    /// The finger lifted at `fraction`. With nothing to commit the bar is handed back and the
    /// picture let go; otherwise one commit seeks there, and the scrub stays in flight until it
    /// lands.
    mutating func scrubDragEnded(at fraction: Double, canCommit: Bool) -> [PlayerTouchEffect] {
        visible = true
        guard canCommit else {
            scrub = .idle
            return [.rearmHide, .cancelScrub]
        }
        scrub = .committing(generation: lastGeneration)
        return [.rearmHide, .commitScrub(generation: lastGeneration, fraction: fraction)]
    }

    /// A drag's commit returned. A newer drag owns the bar by then and keeps it.
    mutating func scrubCommitLanded(generation: Int) {
        if scrub == .committing(generation: generation) { scrub = .idle }
    }

    /// VoiceOver's adjust on the bar: one ±10s step. A burst's dome would otherwise keep drawing
    /// its stale label over the step and take the next tap.
    mutating func accessibilityStep(_ direction: PlayerSeekDirection) -> [PlayerTouchEffect] {
        visible = true
        burst = nil
        return [.rearmHide, .cancelBurstDismissal, .stepSeek(seconds: Self.stepSeconds(direction))]
    }

    /// Another seek-shaped action (an episode jump, a chapter pick) or a track reload: a queued
    /// burst's commit would fire after it and drag playback back to the stale target.
    mutating func dropBurst() -> [PlayerTouchEffect] {
        burst = nil
        return [.dropPendingSeek, .cancelBurstDismissal]
    }

    /// The burst's self-dismissal ran out.
    mutating func burstExpired() { burst = nil }

    /// An input to the auto-hide moved. Losing eligibility stops the timer and regaining it
    /// re-arms; playback resuming re-arms only a chrome that shows.
    func hideTimer(after change: AutoHideInput) -> PlayerTouchEffect? {
        switch change {
        case .pullDragging(let dragging): dragging ? .cancelHide : .rearmHide
        case .desiredPlaying(let playing): playing ? (visible ? .rearmHide : nil) : .cancelHide
        }
    }

    /// Leaving `.playing` brings the chrome back over the loading scrim and drops the burst it
    /// covers, so hiding the chrome again shows a clean surface. A failure unmounts the
    /// controls, and their drag, panels and burst die with them, so it also starts the chrome
    /// over: the status bar and home indicator return over the error scrim, pull-to-dismiss
    /// works there, and a retry re-mounts the controls visible and idle.
    mutating func phaseChanged(from old: PlayerViewModel.Phase, to new: PlayerViewModel.Phase) {
        if case .failed = new {
            self = PlayerTouchChrome()
        } else if old == .playing, new != .playing {
            visible = true
            burst = nil
        }
    }

    // MARK: Private

    private mutating func hide() {
        visible = false
        interaction = PlayerHUDInteraction()
    }

    private static func stepSeconds(_ direction: PlayerSeekDirection) -> Double {
        direction == .forward ? PlayerHUDTuning.clickStepSeconds : -PlayerHUDTuning.clickStepSeconds
    }

    /// One tap of a burst: the same direction extends it (the label accumulates, the dome's clock
    /// holds); a reversal is a fresh burst.
    private mutating func seekStep(_ direction: PlayerSeekDirection, at point: CGPoint,
                                   now: Date) -> [PlayerTouchEffect] {
        let continuing = burst.flatMap { $0.direction == direction ? $0 : nil }
        burst = PlayerSeekBurst(
            direction: direction,
            seconds: (continuing?.seconds ?? 0) + Int(PlayerHUDTuning.clickStepSeconds),
            tapPoint: point,
            trigger: (burst?.trigger ?? 0) + 1,
            burstStart: continuing?.burstStart ?? now,
            lastTap: now
        )
        return [.stepSeek(seconds: Self.stepSeconds(direction)), .rearmBurstDismissal]
    }
}

/// An input the touch chrome's auto-hide depends on.
enum AutoHideInput: Equatable, Sendable {
    case pullDragging(Bool)
    case desiredPlaying(Bool)
}

/// What the view runs for the touch chrome, in order.
enum PlayerTouchEffect: Equatable, Sendable {
    /// Restart the auto-hide, if the chrome is eligible for one.
    case rearmHide
    case cancelHide
    /// Preview one step from the bar's position and debounce the one commit.
    case stepSeek(seconds: Double)
    /// (Re)start the burst's self-dismissal.
    case rearmBurstDismissal
    case cancelBurstDismissal
    /// Drop a queued step commit and the preview it opened.
    case dropPendingSeek
    /// Hold the picture on the preview frame.
    case beginScrubHold
    /// End a drag that has nothing to commit: hand the bar back and let the picture go.
    case cancelScrub
    /// Commit the drag to `fraction`, then report `scrubCommitLanded(generation:)`.
    case commitScrub(generation: Int, fraction: Double)
}
