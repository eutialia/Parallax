import CoreMedia
import Foundation
import Observation

/// The touch player's controls: the chrome (`PlayerTouchChrome`), its auto-hide and burst timers
/// on the app's clock, and the player calls each gesture, chip and menu row comes down to. The
/// player surface builds one per player, runs it for the player's life, and draws from it.
@Observable
public final class PlayerTouchControls {
    public private(set) var chrome = PlayerTouchChrome()

    @ObservationIgnored private let player: PlayerViewModel
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var pullDragging = false
    /// The controls are on screen: the player is running and has not failed. A failure unmounts
    /// them, and their timers and the drag's commit die with them.
    @ObservationIgnored private var mounted = false
    @ObservationIgnored private var hideTimer: Task<Void, Never>?
    @ObservationIgnored private var burstTimer: Task<Void, Never>?
    @ObservationIgnored private var scrubCommit: Task<Void, Never>?

    init(player: PlayerViewModel, clock: any Clock<Duration>, now: @escaping @Sendable () -> Date) {
        self.player = player
        self.clock = clock
        self.now = now
    }

    // MARK: What the controls draw

    public var visible: Bool { chrome.visible }
    public var dragScrubbing: Bool { chrome.dragScrubbing }
    public var statusBarHidden: Bool { chrome.statusBarHidden }
    public var systemOverlaysVisible: Bool { chrome.systemOverlaysVisible }
    public var pullToDismissEnabled: Bool { chrome.pullToDismissEnabled }
    public var segmentPromptEnabled: Bool { chrome.segmentPromptEnabled }
    public var interaction: PlayerHUDInteraction { chrome.interaction }
    /// The shelf's tabs, each only when its list has something in it.
    public var shelfTabs: [PlayerShelfTab] { player.shelfTabs }
    /// The season menu beside the tabs, reading the shown season, while the Episodes shelf is open
    /// on a series with more than one season. Nil hides it.
    public var seasonMenuTitle: String? { chrome.interaction.shelf == .episodes ? player.seasonShelf?.menuTitle : nil }
    /// An open shelf owns the screen: the top bar and the centre transport hide, and the chips
    /// and the bar dim and take no input.
    public var shelfOwnsScreen: Bool { chrome.interaction.shelf != nil }
    /// The double-tap burst, while it draws over a hidden chrome.
    public var shownBurst: PlayerSeekBurst? {
        chrome.showsBurst(playbackReady: player.acceptsPlaybackCommands) ? chrome.burst : nil
    }
    /// The centre transport: out until the stream plays, while the stall ring holds its spot, and
    /// while a drag-scrub's commit is in flight, so the paused glyph can't flash before the seek's
    /// buffering scrim. An open shelf takes its place.
    public var showsTransport: Bool {
        player.phase == .playing && !player.showsStallScrim && !chrome.scrubInFlight && !shelfOwnsScreen
    }

    // MARK: The player's life

    /// Runs for as long as the player is on screen: the controls follow the player's phase and its
    /// transport intent, and stop their timers when it ends.
    public func run() async {
        var last = watch()
        mount(last.phase)
        for await watch in Observations(watch) where watch != last {
            defer { last = watch }
            if watch.phase != last.phase {
                mutateChrome { $0.phaseChanged(from: last.phase, to: watch.phase) }
                mount(watch.phase)
            }
            if watch.playing != last.playing {
                apply(mutateChrome { $0.hideTimer(after: .desiredPlaying(watch.playing)) })
            }
            // A shelf whose tab has gone closes with it.
            if let shelf = chrome.interaction.shelf, !watch.tabs.contains(shelf) {
                apply(mutateChrome { $0.closeShelf() })
            }
        }
        unmount()
    }

    private struct Watch: Equatable, Sendable {
        let phase: PlayerViewModel.Phase
        let playing: Bool
        let tabs: [PlayerShelfTab]
    }

    private func watch() -> Watch {
        Watch(phase: player.phase, playing: player.desiredPlaying, tabs: player.shelfTabs)
    }

    private func mount(_ phase: PlayerViewModel.Phase) {
        if case .failed = phase { unmount(); return }
        guard !mounted else { return }
        mounted = true
        rearmHide()
    }

    private func unmount() {
        mounted = false
        hideTimer?.cancel()
        burstTimer?.cancel()
        scrubCommit?.cancel()
    }

    // MARK: Gestures

    /// A tap-up at `point` on a surface `size` big. The outer thirds are the double-tap seek zones.
    public func tap(at point: CGPoint, in size: CGSize) {
        apply(mutateChrome {
            $0.tap(zone: PlayerTouchChrome.zone(at: point.x, width: size.width), at: point, now: now(),
                   playbackReady: player.acceptsPlaybackCommands, durationKnown: durationSeconds > 0)
        })
    }

    /// A finger on the scrub bar moved to `fraction` of it. Before the stream has a length there is
    /// nothing to scrub against.
    public func scrubDragged(to fraction: Double) {
        let duration = durationSeconds
        guard player.acceptsPlaybackCommands, duration > 0 else { return }
        if !chrome.dragScrubbing { apply(mutateChrome { $0.scrubDragChanged() }) }
        player.beginPreview(
            at: CMTime(seconds: fraction * duration, preferredTimescale: 600),
            continuous: true
        )
    }

    /// The finger lifted at `fraction` of the bar.
    public func scrubEnded(at fraction: Double) {
        let canCommit = player.acceptsPlaybackCommands && player.engine != nil && durationSeconds > 0
        apply(mutateChrome { $0.scrubDragEnded(at: fraction, canCommit: canCommit) })
    }

    /// VoiceOver's adjust on the scrub bar: one ±10 s step.
    public func adjustScrubBar(_ direction: PlayerSeekDirection) {
        guard player.acceptsPlaybackCommands, durationSeconds > 0 else { return }
        apply(mutateChrome { $0.accessibilityStep(direction) })
    }

    /// The pull-to-dismiss drag began or ended. While it is live the chrome holds still.
    public func pullDragChanged(_ dragging: Bool) {
        pullDragging = dragging
        apply(mutateChrome { $0.hideTimer(after: .pullDragging(dragging)) })
    }

    // MARK: Buttons and menus

    /// Any touch on the chrome: bring it back and restart the auto-hide.
    public func reveal() {
        apply(mutateChrome { $0.reveal() })
    }

    public func togglePlayPause() {
        reveal()
        player.togglePlayPause()
    }

    public func playPrevious() {
        reveal()
        apply(mutateChrome { $0.dropBurst() })
        Task { await player.playPrevious() }
    }

    public func playNext() {
        reveal()
        apply(mutateChrome { $0.dropBurst() })
        Task { await player.playNext() }
    }

    public func startPiP() {
        reveal()
        player.startPiP()
    }

    public func open(_ menu: PlayerTrackMenuKind) {
        apply(mutateChrome { $0.openPanel(menu) })
    }

    /// A tap outside the open panel: close it, and keep the chrome up.
    public func closeMenu() {
        apply(mutateChrome { $0.closePanel() })
        reveal()
    }

    public func debugSheetChanged(open: Bool) {
        apply(mutateChrome { $0.debugSheetChanged(open: open) })
    }

    /// Picks `row` and closes its panel. An audio switch drops a queued burst, whose commit would
    /// land after it and drag playback back.
    public func pick(_ row: PlayerMenuRow) {
        player.armIndicator(for: row)
        apply(mutateChrome { $0.closePanel() })
        reveal()
        switch row.choice {
        case .audio: apply(mutateChrome { $0.dropBurst() })
        case .subtitle, .rate, .season: break
        }
        Task { await player.choose(row) }
    }

    /// A tab under the bar: it opens its shelf, or closes it when it is the open one.
    public func choose(_ tab: PlayerShelfTab) {
        if chrome.interaction.shelf == tab {
            apply(mutateChrome { $0.closeShelf() })
        } else {
            mutateChrome { $0.openShelf(tab) }
            player.shelfOpened(tab)
        }
    }

    /// A swipe down on the open shelf.
    public func closeShelf() {
        apply(mutateChrome { $0.closeShelf() })
    }

    /// An episode or video card: it plays at once, and the shelf closes. A queued burst would
    /// seek the new item's stream. The card of what is playing does nothing.
    public func play(_ entry: PlayerViewModel.PlaylistEntry) {
        guard entry.id != player.playingEntryID else { return }
        apply(mutateChrome { $0.closeShelf() })
        apply(mutateChrome { $0.dropBurst() })
        Task { await player.play(entry) }
    }

    /// A chapter card: playback seeks to its start, and the shelf closes. A queued burst would
    /// land after it and drag playback back.
    public func seek(to card: PlayerChapterCard) {
        apply(mutateChrome { $0.closeShelf() })
        apply(mutateChrome { $0.dropBurst() })
        Task { await player.seekToChapter(card.chapter) }
    }

    /// Runs `step` on a local copy and assigns `chrome = next` so `@Observable`'s `set` runs its
    /// `Equatable` `shouldNotifyObservers` check (in-place `mutating` calls go through `_modify`,
    /// notifying observers unconditionally even on no-ops like `reveal()` while already visible).
    private func mutateChrome<T>(_ step: (inout PlayerTouchChrome) -> T) -> T {
        var next = chrome
        let result = step(&next)
        chrome = next
        return result
    }

    // MARK: Effects

    private var durationSeconds: Double { CMTimeGetSeconds(player.currentDuration) }

    private func apply(_ effects: [PlayerTouchEffect]) {
        effects.forEach(apply)
    }

    private func apply(_ effect: PlayerTouchEffect?) {
        switch effect {
        case nil:
            break
        case .rearmHide:
            rearmHide()
        case .cancelHide:
            hideTimer?.cancel()
        case .stepSeek(let seconds):
            stepSeek(by: seconds)
        case .rearmBurstDismissal:
            burstTimer?.cancel()
            burstTimer = after(PlayerTouchChrome.burstDuration) { $0.mutateChrome { $0.burstExpired() } }
        case .cancelBurstDismissal:
            burstTimer?.cancel()
        case .dropPendingSeek:
            // A burst whose commit is dropped must not leave the bar split.
            player.cancelPreview()
            player.cancelPendingSeek()
        case .beginScrubHold:
            player.beginScrubHold()
        case .cancelScrub:
            // Nothing will commit, so nothing else would end the hold or hand the bar back.
            player.cancelPreview()
            player.endScrubHold()
        case .commitScrub(let generation, let fraction):
            player.endScrubPreview()
            let target = CMTime(seconds: fraction * durationSeconds, preferredTimescale: 600)
            scrubCommit?.cancel()
            scrubCommit = Task { [weak self, player] in
                await player.commitSeek(to: target)
                // Cancelled: the player went away mid-seek.
                guard !Task.isCancelled else { return }
                self?.mutateChrome { $0.scrubCommitLanded(generation: generation) }
            }
        }
    }

    private func rearmHide() {
        hideTimer?.cancel()
        guard mounted, chrome.autoHideEligible(pullDragging: pullDragging, desiredPlaying: player.desiredPlaying)
        else { return }
        hideTimer = after(PlayerTouchChrome.autoHideDelay) { $0.mutateChrome { $0.autoHideFired() } }
    }

    /// One step from where the bar shows: the model previews it and the coalescer commits once the
    /// steps settle. Without an engine no commit would land to clear the preview.
    private func stepSeek(by seconds: Double) {
        guard player.engine != nil else { return }
        let target = min(max(CMTimeGetSeconds(player.virtualPosition) + seconds, 0), durationSeconds)
        player.beginPreview(at: CMTime(seconds: target, preferredTimescale: 600))
        player.scheduleSeek(to: target)
    }

    private func after(_ delay: Duration, _ fire: @escaping (PlayerTouchControls) -> Void) -> Task<Void, Never> {
        Task { [weak self, clock] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard let self else { return }
            fire(self)
        }
    }
}

#if DEBUG
extension PlayerTouchControls {
    /// Controls for `PlayerViewModel.previewPlaying()`, on the wall clock.
    public static func preview(for player: PlayerViewModel) -> PlayerTouchControls {
        PlayerTouchControls(player: player, clock: ContinuousClock(), now: Date.init)
    }
}
#endif
