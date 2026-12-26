import CoreMedia
import Foundation
import Observation

/// The remote-driven player's controls: the HUD (`PlayerTVHUD` around `reduce`), its idle timer
/// and the floor bar's landing on the app's clock, and the player calls each remote event, chip
/// and menu row comes down to. The player surface builds one per player, runs it for the
/// player's life, and draws from it.
@Observable
public final class PlayerRemoteControls {
    private(set) var hud = PlayerTVHUD()
    /// The floor's landing bar outlives the seek that mounted it by `landing`, so the crossing it
    /// shows can play out.
    public private(set) var landingLingers = false

    @ObservationIgnored private let player: PlayerViewModel
    @ObservationIgnored private let presenter: PlaybackPresenter
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let elapsed: @Sendable () -> Duration
    @ObservationIgnored private let landing: Duration
    @ObservationIgnored private var idleTimer: Task<Void, Never>?
    @ObservationIgnored private var landingTimer: Task<Void, Never>?
    @ObservationIgnored private var lastActivity: Duration?

    /// A pan streams a delta a frame; re-arming a multi-second timer for each would churn for
    /// nothing, so activity re-arms it at most this often.
    static let activityCoalescing: Duration = .milliseconds(250)

    init(player: PlayerViewModel, presenter: PlaybackPresenter, clock: any Clock<Duration>, landing: Duration) {
        self.player = player
        self.presenter = presenter
        self.clock = clock
        self.elapsed = clock.stopwatch()
        self.landing = landing
    }

    // MARK: What the controls draw

    public var state: PlayerHUDState { hud.state }
    public var interaction: PlayerHUDInteraction { hud.interaction }
    /// The shelf's tabs, each only when its list has something in it.
    public var shelfTabs: [PlayerShelfTab] { player.shelfTabs }
    /// The season menu beside the tabs, reading the shown season, while the Episodes shelf is open
    /// on a series with more than one season. Nil hides it.
    public var seasonMenuTitle: String? { hud.interaction.shelf == .episodes ? player.seasonShelf?.menuTitle : nil }
    /// An open shelf owns the screen: the title and the centre transport hide, and the chips and
    /// the bar dim and take no focus.
    public var shelfOwnsScreen: Bool { hud.interaction.shelf != nil }
    /// The raw remote adapter owns the presses on the floor's surfaces. Under the chrome the focus
    /// engine drives, and under the switch-failure scrim its buttons must be able to take focus.
    public var takesRemotePresses: Bool { !hud.state.chromeUp && player.trackSwitchFailure == nil }
    /// A swipe or a step on the HUD's bar owns the screen: every other control hides and takes no
    /// focus, and the picture dims, until the seek lands or is cancelled.
    public var barOwnsScreen: Bool { hud.scrubbingBar }
    /// The picture dims under every scrub: the floor's lone bar and the HUD's.
    public var dimsVideo: Bool { hud.state.dimsVideo || hud.scrubbingBar }
    /// The lone bar on the floor: while it scrubs, and through a seek's landing.
    public var showsFloorScrubBar: Bool {
        hud.state.showsFloorScrubBar(landing: player.seekSpan != nil || landingLingers,
                                     loading: player.phase == .loading)
    }
    /// Whether the floor scrub bar shows its floating bubble (preview card + timestamp + chapter):
    /// active while the remote is previewing a floor swipe or ±10 s click-seek, then dismissing as
    /// one unit the instant the seek commits or cancels (matching iOS drag-scrub).
    public var showsFloorScrubBubble: Bool {
        hud.state.dimsVideo && player.isPreviewBubbleActive
    }
    /// Whether the full-HUD scrubber shows its floating preview bubble (preview card + timestamp +
    /// chapter): active during both analog swipes and ±10 s click steps on the focused HUD
    /// scrubber, then dismissing as one unit when the seek commits or cancels.
    public var showsHUDScrubBubble: Bool {
        hud.state.chromeUp && player.isPreviewBubbleActive
    }
    /// The bar's head springs for a step or a landing, never under a finger.
    public var animatesDiscreteStep: Bool { hud.state.animatesDiscreteStep(flightAlive: player.flight != nil) }
    /// The paused glyph over the floor: live playback, nothing scrubbing or stalling, no chrome,
    /// and not the finished film the player is about to close on.
    public var showsPausedOverlay: Bool {
        player.phase == .playing && !hud.state.dimsVideo && !player.showsStallScrim
            && !hud.state.chromeUp && !player.playbackDidComplete
    }
    /// The segment button shows over the clean floor only.
    public var segmentPromptEnabled: Bool { hud.state == .floor }

    // MARK: The player's life

    /// Runs for as long as the player is on screen.
    public func run() async {
        var last = watch()
        if !last.failed { apply(mutateHUD { $0.surfaceAppeared() }) }
        if last.landing { landingLingers = true }
        for await watch in Observations(watch) where watch != last {
            defer { last = watch }
            if last.failed, !watch.failed { apply(mutateHUD { $0.surfaceAppeared() }) }
            // A failed player's surface is down: nothing on it follows the player until it is back.
            guard !watch.failed else {
                landingLingers = false
                continue
            }
            if watch.accepts != last.accepts { apply(mutateHUD { $0.acceptanceChanged(to: watch.accepts) }) }
            if watch.playing != last.playing, hud.state == .fullHUD {
                if watch.playing { restartIdleTimer() } else { idleTimer?.cancel() }
            }
            if last.flightAlive, !watch.flightAlive {
                mutateHUD { $0.seekSettled() }
                if hud.state.chromeUp { restartIdleTimer() }
            }
            if watch.landing != last.landing { landingChanged(watch.landing) }
            // A shelf whose tab has gone closes with it.
            if let shelf = hud.interaction.shelf, !watch.tabs.contains(shelf) { closeShelf() }
        }
        idleTimer?.cancel()
        landingTimer?.cancel()
        landingLingers = false
    }

    private struct Watch: Equatable, Sendable {
        let failed: Bool
        let accepts: Bool
        let playing: Bool
        let flightAlive: Bool
        let landing: Bool
        let tabs: [PlayerShelfTab]
    }

    private func watch() -> Watch {
        Watch(failed: player.phase.isFailed, accepts: player.acceptsPlaybackCommands,
              playing: player.desiredPlaying, flightAlive: player.flight != nil, landing: player.seekSpan != nil,
              tabs: player.shelfTabs)
    }

    private func landingChanged(_ landing: Bool) {
        landingTimer?.cancel()
        guard !landing else { landingLingers = true; return }
        landingTimer = after(self.landing) { $0.landingLingers = false }
    }

    // MARK: Remote input

    /// One remote event from the raw adapter, the focused scrubber or the Play/Pause button.
    public func send(_ event: RemoteEvent) {
        let context = PlayerTVHUDContext(
            shownProgress: player.virtualFraction,
            durationSeconds: durationSeconds,
            acceptsPlaybackCommands: player.acceptsPlaybackCommands,
            isPlaying: player.phase == .playing,
            segmentPromptShowing: player.segmentPromptGate.promptVisible(enabled: segmentPromptEnabled),
            hasPendingSeek: player.pendingSeekTarget != nil
        )
        update { $0.send(event, context) }
    }

    /// A window-level pan. Under the chrome only a horizontal pan on the focused scrubber scrubs.
    public func pan(_ event: RemoteEvent) {
        guard hud.routesPan(event) else { return }
        send(event)
    }

    /// A left or right press on the focused scrubber. Before the stream has a length there is
    /// nothing to step through.
    public func step(_ direction: ClickDirection) {
        guard player.acceptsPlaybackCommands else { return }
        send(.click(direction))
    }

    /// The full HUD's scrubber took or lost focus.
    public func scrubberFocusChanged(_ focused: Bool) {
        if hud.scrubberFocused != focused { hud.scrubberFocused = focused }
        noteActivity()
    }

    /// Any press, pan or focus move the remote made, including the focus engine's moves under the
    /// chrome, which never reach `send`: it keeps the chrome up mid-navigation.
    public func noteActivity() {
        let now = elapsed()
        if let lastActivity, now - lastActivity < Self.activityCoalescing { return }
        lastActivity = now
        restartIdleTimer()
    }

    // MARK: Buttons and menus

    public func togglePlayPause() {
        player.togglePlayPause()
    }

    /// An episode jump drops a click-step still waiting to commit, which would seek the new
    /// episode's stream.
    public func playPrevious() {
        dropPendingStep()
        Task { await player.playPrevious() }
    }

    public func playNext() {
        dropPendingStep()
        Task { await player.playNext() }
    }

    /// Back: closes the open panel or shelf, else folds the HUD (or, before anything resolves,
    /// exits).
    public func back() {
        if hud.interaction.panel != nil {
            closeMenu()
        } else if hud.interaction.shelf != nil {
            closeShelf()
        } else {
            send(.menu)
        }
    }

    /// A tab under the bar opens its shelf, in place of another's; the open shelf's own tab
    /// closes it.
    public func choose(_ tab: PlayerShelfTab) {
        guard hud.interaction.shelf != tab else { closeShelf(); return }
        update { $0.interaction.panel = nil; $0.interaction.shelf = tab; return [] }
        player.shelfOpened(tab)
    }

    private func closeShelf() {
        update { $0.interaction.shelf = nil; return [] }
    }

    /// An episode or video card: it plays at once, and the shelf closes. A step still waiting to
    /// commit would seek the new item's stream. The card of what is playing does nothing.
    public func play(_ entry: PlayerViewModel.PlaylistEntry) {
        guard entry.id != player.playingEntryID else { return }
        closeShelf()
        dropPendingStep()
        Task { await player.play(entry) }
    }

    /// A chapter card: playback seeks to its start, and the shelf closes. A step still waiting to
    /// commit would land after it and drag playback back.
    public func seek(to card: PlayerChapterCard) {
        closeShelf()
        dropPendingStep()
        Task { await player.seekToChapter(card.chapter) }
    }

    public func open(_ menu: PlayerTrackMenuKind) {
        update { $0.interaction.panel = PlayerPanel(kind: menu); return [] }
    }

    public func closeMenu() {
        update { $0.interaction.panel = nil; return [] }
    }

    /// A click on the empty surface under the chrome closes whatever is open.
    public func closeAll() {
        update { $0.interaction = PlayerHUDInteraction(); return [] }
    }

    public func debugSheetChanged(open: Bool) {
        update { $0.interaction.debugOpen = open; return [] }
    }

    /// Picks `row` and closes its panel. An audio switch drops a click-step still waiting to
    /// commit, which would land after it and drag playback back.
    public func pick(_ row: PlayerMenuRow) {
        player.armIndicator(for: row)
        closeMenu()
        switch row.choice {
        case .audio: dropPendingStep()
        case .subtitle, .rate, .season: break
        }
        Task { await player.choose(row) }
    }

    /// A dropped step must not leave the bar split on its preview.
    private func dropPendingStep() {
        player.cancelPreview()
        player.cancelPendingSeek()
    }

    // MARK: Effects

    private var durationSeconds: Double { CMTimeGetSeconds(player.currentDuration) }

    /// Runs `step` on a local copy and assigns `hud = next` so `@Observable`'s `set` runs its
    /// `Equatable` `shouldNotifyObservers` check (in-place `inout` mutations go through `_modify`,
    /// notifying observers unconditionally even on no-op pan deltas while already in `.swipeScrub`).
    private func mutateHUD<T>(_ step: (inout PlayerTVHUD) -> T) -> T {
        var next = hud
        let result = step(&next)
        hud = next
        return result
    }

    /// One step of the HUD. An open menu suspends the full HUD's auto-hide; closing the last one
    /// re-arms it, whichever step closed it.
    private func update(_ step: (inout PlayerTVHUD) -> [PlayerTVHUDEffect]) {
        let menuWasOpen = hud.interaction.menuOpen
        apply(mutateHUD(step))
        switch (menuWasOpen, hud.interaction.menuOpen) {
        case (false, true): idleTimer?.cancel()
        case (true, false): restartIdleTimer()
        default: break
        }
    }

    private func apply(_ effects: [PlayerTVHUDEffect]) {
        for effect in effects {
            switch effect {
            case .player(let batch): run(batch)
            case .flushPendingSeek: player.flushPendingSeek()
            case .dropPendingSeek: player.cancelPendingSeek()
            case .scheduleClickSeek(let target): scheduleClickSeek(to: target)
            case .activateSegmentPrompt: player.activateSegmentPrompt()
            case .expireSegmentPrompt: player.segmentPromptGate.expirePrompt()
            case .restartIdleTimer: restartIdleTimer()
            case .cancelIdleTimer: idleTimer?.cancel()
            case .cancelPreview: player.cancelPreview()
            case .endScrubHold: player.endScrubHold()
            }
        }
    }

    /// The one debounced commit for a click step. The click-seek bar drops the moment that seek
    /// lands rather than riding out its idle timeout.
    private func scheduleClickSeek(to target: Double) {
        let duration = durationSeconds
        guard duration > 0 else { return }
        player.scheduleSeek(to: target * duration) { [weak self] in
            guard let self, !Task.isCancelled, case .clickSeek = hud.state else { return }
            send(.idle)
        }
    }

    /// A reducer batch, in order. The previews and the exit run with the press: the bar draws off
    /// the model, and the exit must fence a start still in flight. The engine effects run in one
    /// task so an ordered pair like seek-then-release can't race.
    private func run(_ effects: [PlayerEffect]) {
        var engineEffects: [PlayerEffect] = []
        for effect in effects {
            switch effect {
            case .exit:
                presenter.dismiss()
            case .preview(let progress):
                let duration = durationSeconds
                guard duration > 0 else { continue }
                player.beginPreview(
                    at: CMTime(seconds: progress * duration, preferredTimescale: 600),
                    continuous: true
                )
            case .cancelPreview:
                player.cancelPreview()
            case .seek:
                player.endScrubPreview()
                engineEffects.append(effect)
            case .holdStillFrame, .releaseHold, .togglePlayPause:
                engineEffects.append(effect)
            }
        }
        guard !engineEffects.isEmpty else { return }
        Task { [player] in
            for effect in engineEffects { await Self.apply(effect, to: player) }
        }
    }

    private static func apply(_ effect: PlayerEffect, to player: PlayerViewModel) async {
        switch effect {
        case .holdStillFrame:
            player.beginScrubHold()
        case .releaseHold:
            player.endScrubHold()
        case .seek(let progress):
            let duration = CMTimeGetSeconds(player.currentDuration)
            // No commit is coming to end the hold.
            guard duration > 0 else { player.endScrubHold(); return }
            await player.commitSeek(to: CMTime(seconds: progress * duration, preferredTimescale: 600))
        case .togglePlayPause:
            player.togglePlayPause()
        case .preview, .cancelPreview, .exit:
            break
        }
    }

    /// Re-arms the current state's inactivity timer, which feeds the HUD `.idle` when it runs out.
    private func restartIdleTimer() {
        idleTimer?.cancel()
        guard let timeout = hud.idleTimeout(desiredPlaying: player.desiredPlaying, flightAlive: player.flight != nil)
        else { return }
        idleTimer = after(timeout) { $0.send(.idle) }
    }

    private func after(_ delay: Duration, _ fire: @escaping (PlayerRemoteControls) -> Void) -> Task<Void, Never> {
        Task { [weak self, clock] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard let self else { return }
            fire(self)
        }
    }
}

extension PlayerViewModel.Phase {
    var isFailed: Bool {
        if case .failed = self { true } else { false }
    }
}
