import Foundation
import Observation
import os
import CoreMedia
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

/// The active SMB/local session's resume-tracking state — see `PlayerViewModel.fileSession`.
/// Existence ⟺ there's a live SMB session with an id (non-optional `itemID`); Jellyfin
/// sessions leave it nil. Cleared as ONE value via `clearSMBSession()`.
private struct FileSessionState {
    /// The `FileResumeStore` key progress beats persist under. Set from
    /// `FilePlaybackItem.resumeKey` in `start(fileItem:)`.
    var resumeKey: FileResumeKey
    /// When a resume position was last persisted, on `PlayerViewModel.elapsed` — throttles the
    /// `.playing`/`.paused` beat writes to one per ~10s, mirroring the Jellyfin progress-report
    /// cadence. Nil until the first write, which always goes out.
    var lastResumeWrite: Duration?
    /// The newest throttled save spawned by `saveSMBResumeThrottled`. Each save awaits the one
    /// before it, so saves land in spawn order and an older position never overwrites a newer
    /// one. A stale save must not outrun a terminal write: `stop()` and `.ended` await the chain
    /// (via `clearSMBSession()`) before their own save/clear, so a delayed beat can never land on
    /// the store actor AFTER the terminal write and resurrect a resume.
    var resumeSaveTask: Task<Void, Never>?
}

@Observable
@MainActor
public final class PlayerViewModel {
    public enum Phase: Equatable {
        case idle
        case loading
        case playing
        case failed(AppError)

        public static func == (lhs: Phase, rhs: Phase) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle), (.loading, .loading), (.playing, .playing):
                return true
            case let (.failed(l), .failed(r)):
                return l.diagnosticDescription == r.diagnosticDescription
            default:
                return false
            }
        }
    }

    /// `phase`, plus what a `.loading` is covering.
    private enum Surface {
        case idle
        case loading(Cover)
        case playing
        case failed(AppError)
    }

    /// What `.loading` is covering.
    private enum Cover {
        /// Nothing of this item is on screen yet: a first play or an episode handoff.
        case cold
        /// An engine-reusing reload over a live frame, and the intent it honors. It ends where
        /// the phase leaves `.loading` — on the NEW session's first live beat, several hundred
        /// ms after the drain returned — so it spans the reload's TAIL too. Ending it with the
        /// drain instead is what used to unmount the chip row and fold a live scrub for that
        /// tail, and spent the last stretch of every scrub claiming an audio switch.
        case reload(PendingReload)
    }

    /// `didSet` rather than a line at each of the ten `.failed` sites: a failed session
    /// publishes no further position beat, so a seek hold left standing has nothing left that
    /// could ever hand the bar back — it would ride under the error scrim and into the retry as
    /// a resume point nothing played. Every route into `.failed` owes that, and a rule the
    /// property enforces cannot be forgotten by the next one.
    private var surface: Surface = .idle {
        didSet {
            if case .failed = surface { releaseSeekHold(); diagnostics.cancelOpen() }
        }
    }

    public var phase: Phase {
        switch surface {
        case .idle: .idle
        case .loading: .loading
        case .playing: .playing
        case .failed(let error): .failed(error)
        }
    }

    /// Raises the loading cover, keeping a reload's when one is already up.
    private func coverLoading() {
        if case .loading = surface { return }
        surface = .loading(.cold)
    }
    /// The engine this session is driving, nil before the first `loadAndPlay` and after
    /// `stop()`. Read-only here: `engineSlot` owns the lifetime. A view reading this reads
    /// `EngineSlot.current`, so it observes the slot.
    public var engine: (any PlaybackEngine)? { engineSlot.current }

    private let engineSlot = EngineSlot()

    public var isPiPAvailable: Bool { engine != nil }
    public var isVideoAirPlayAvailable: Bool { engine != nil }

    /// PiP start action, pushed up from the AVKit video host (`onPiPReady`) once its PiP
    /// controller is ready. Nil until a host mounts, so `startPiP()` is a safe no-op in tests.
    public var startPiPAction: (@MainActor () -> Void)?
    public func startPiP() { startPiPAction?() }

    /// Freeze/unfreeze the video surface's last frame, pushed up from the video host
    /// (`onFreezeReady`) like the PiP actions, and nil until a host mounts, so both are
    /// safe no-ops in tests. The VM freezes at the top of an engine-reusing reload
    /// (`reloadTranscode`) and unfreezes on the swapped-in session's first LIVE beat
    /// (`.playing` OR `.paused`, since a paused player's reload is re-paused and never
    /// plays), keeping the last frame under the loading veil instead of the black
    /// `replaceCurrentItem` flush. `surfaceFrozen` gates the beat-side unfreeze so
    /// ordinary beats never call into the host.
    ///
    /// `beginExit()` freezes too and never unfreezes: the engine stops under the surface
    /// to end audio, and the still is what the card slides out on.
    public var freezeSurfaceAction: (@MainActor () -> Void)?
    public var unfreezeSurfaceAction: (@MainActor () -> Void)?
    private var surfaceFrozen = false
    private func freezeVideoSurface() {
        guard !surfaceFrozen else { return }
        surfaceFrozen = true
        freezeSurfaceAction?()
    }
    /// The exit fence lives HERE, not at the call sites, because the exit freeze has to
    /// survive beats that arrive after it: the exit's `pause()` emits a `.paused` beat
    /// synchronously. That beat would crossfade the
    /// still away mid-slide-out: a visible cut to black. `stop()` is fenced by the same flag; the one path that comes back
    /// (`retry()`/`replacePlayback` → `resetForReplay`) releases the frame itself, right
    /// after it disarms the fence and before the fresh `start`.
    private func unfreezeVideoSurface() {
        guard !isExiting, surfaceFrozen else { return }
        surfaceFrozen = false
        unfreezeSurfaceAction?()
    }
    public private(set) var availableAudioTracks: [AudioTrack] = []
    public private(set) var availableSubtitleTracks: [SubtitleTrack] = []
    public private(set) var selectedAudioTrack: AudioTrack? = nil
    public private(set) var selectedSubtitleTrack: SubtitleTrack? = nil
    /// The subtitle the app draws itself: its renderer, what it was loaded with, and the fetch
    /// behind it.
    private let subtitleDisplay: SubtitleDisplay
    public var subtitleRenderer: SubtitleRenderer? { subtitleDisplay.renderer }
    public var sidecarSubtitleInfo: SidecarSubtitleInfo? { subtitleDisplay.shownInfo }
    /// Where each subtitle the app draws is fetched from, by the stream index in its row's id.
    /// Jellyfin fills it from `resolved.subtitleStreamURLs`; SMB from the sidecar files found
    /// beside the video.
    private var subtitleURLs: [Int: URL] = [:]
    /// The line streams of the text subtitles stored in the played file, by stream.
    private var fileSubtitles: [Int: FileSubtitle] = [:]
    /// What was on screen when the selected subtitle of the file's own was picked. Such a pick
    /// lands at once, before any of its lines is read, so this is what a failure goes back to.
    private var subtitleBeforeFileSubtitle: SubtitleTrack?
    private func subtitleDocument(for track: SubtitleTrack?) -> SubtitleDocument? {
        guard let track, let url = track.id.jellyfinStreamIndex.flatMap({ subtitleURLs[$0] }) else { return nil }
        return SubtitleDocument(url: url, languageCode: track.languageCode)
    }
    /// What the subtitle overlay's `SubtitleDriver` reads each tick.
    public var subtitleFeed: SubtitleFeed {
        SubtitleFeed(
            source: { [weak self] in
                guard let self, let renderer = subtitleRenderer else { return nil }
                return (renderer, subtitleDisplay.rendererGeneration)
            },
            engineSeconds: { [weak self] in
                guard let now = self?.engine?.currentTime, now.isValid else { return nil }
                return CMTimeGetSeconds(now)
            },
            clock: clock
        )
    }
    /// The subtitle track whose sidecar is being fetched right now — the subtitle chip
    /// spins on its own glyph, and the menu row's check column with it.
    public var loadingSubtitleTrackID: TrackID? {
        guard let url = subtitleDisplay.loading?.url else { return nil }
        return subtitleURLs.first { $0.value == url }.map { .jellyfinStream($0.key) }
    }
    /// Bumps once per sidecar fetch that failed and put the selection back; the subtitle chip
    /// keys its failure animation on it.
    public private(set) var subtitleFetchFailureTick = 0
    @ObservationIgnored private var announcementListeners: [UUID: AsyncStream<String>.Continuation] = [:]
    /// The subtitle on screen: the last one that LANDED (a drawn sidecar, an engine track, a
    /// burn-in, or Off), never an optimistic pick. A sidecar that doesn't land hands the selection
    /// back to it, once (`sidecarFailed`).
    private var landedSubtitle: SubtitleTrack?
    /// The user's pick on its way to the screen. Its language is remembered when it lands; a pick
    /// that doesn't land (a failed load, a newer pick, the session's end) never reaches the server.
    private var pendingSubtitlePick: SubtitlePick?
    private struct SubtitlePick { let track: SubtitleTrack? }
    public private(set) var currentPosition: CMTime = .zero {
        didSet { segmentPromptGate.playheadMoved(toSegment: segmentUnderPlayhead?.id) }
    }
    public private(set) var currentDuration: CMTime = .zero

    /// The single source of truth for "do we have a real, scrubbable runtime?" — the player is
    /// interactive (`phase == .playing`) the instant frames render, but the timeline is only
    /// seekable once a length is known. Incomplete media (a truncated SMB file whose trailing
    /// moov atom isn't downloaded) plays with an `.indefinite` duration that never resolves;
    /// `CMTime.isNumeric` is false for `.indefinite`/`.invalid`, and the `> 0` rejects the `.zero`
    /// the duration inits to before the first beat. Every "is the duration usable?" check (the
    /// scrubber's seek guards, the progress bar's indeterminate affordance, chapter ticks) reads
    /// this one predicate so they can't drift.
    public var hasKnownDuration: Bool {
        currentDuration.isNumeric && CMTimeGetSeconds(currentDuration) > 0
    }
    /// Absolute media time the contiguous buffer around the playhead extends to
    /// (from the engine's beats). Nil when no loaded range contains the playhead or
    /// while a (re)load is buffering fresh.
    private(set) var bufferedTo: CMTime?

    /// 0...1 fraction of the duration the buffer extends to — the progress bar's
    /// middle "instant seek" layer. Seeks landing inside it complete without a
    /// server round-trip, so the bar shows the user where scrubbing is free.
    public var bufferedFraction: Double? {
        guard let bufferedTo else { return nil }
        let dur = CMTimeGetSeconds(currentDuration)
        let end = CMTimeGetSeconds(bufferedTo)
        guard dur > 0, end.isFinite else { return nil }
        return (end / dur).unitClamped
    }

    /// The stretches of a bridged file's video that hold no pictures, as its delivery has
    /// found them so far.
    private var emptyStretches: [EmptyStretch] = []
    private var emptyStretchWatch: Task<Void, Never>?

    /// The part of the seek bar each empty stretch covers, as 0...1 of the duration: the
    /// bar's marks for where the file has nothing to show.
    public var emptyStretchFractions: [ClosedRange<Double>] {
        EmptyStretchLanding.fractions(of: emptyStretches, duration: CMTimeGetSeconds(currentDuration))
    }

    /// Where playback HONESTLY is, as opposed to where the bar is currently promising it will
    /// be. The two come apart for exactly one window: `currentPosition` is overwritten with the
    /// seek target on the beat a commit arms its flight, so from that instant until the engine
    /// takes the seek it reads a place the picture has not reached — while the flight still
    /// carries the position it jumped away from, which is where the picture actually sits.
    ///
    /// `.landing` is where that stops being true: a `.projected` beat is the engine's estimate
    /// off its OWN seek target, which the seek-settle contract calls display-safe — the picture
    /// is at (or running from) it. From that beat the published clock is honest again, so this
    /// reads it, and a gesture that starts during the settle anchors on the target rather than
    /// on a position the picture has already left.
    ///
    /// This is not what the bar draws at rest. Outside a gesture the concrete indicator stays
    /// parked at A until the flight ends (`ScrubIndicators.land()`), whatever stage it reached.
    ///
    /// Two readers, and they have to be the same expression or the bar contradicts itself: the
    /// CONCRETE indicator draws this during a gesture (`PlayerScrubBar`, as `concreteFraction`),
    /// and every new flight anchors its `played` on it (`beginPreview`, `commitSeek`) — so a
    /// scrub made over a seek that never landed CHAINS back to the original A instead of claiming
    /// a B nothing ever played, and the crossing it commits starts from the dot the user has been
    /// looking at. That is the whole chaining rule, and it exists only here.
    var concretePosition: CMTime {
        guard let flight else { return currentPosition }
        return flight.stage == .landing ? currentPosition : flight.played
    }

    /// The position the bar's VIRTUAL indicator draws, and the one every step, click and swipe
    /// accumulates on: the gesture's own promise while a preview is up, otherwise the published
    /// clock (which a commit pins on its target until the engine lands). `concretePosition` is
    /// the other half of the pair — where the picture actually is.
    public var virtualPosition: CMTime {
        if let flight, flight.stage == .previewing { return flight.requested }
        return currentPosition
    }

    /// `virtualPosition` as a 0…1 track fraction; 0 when the runtime isn't scrubbable.
    public var virtualFraction: Double { fraction(of: virtualPosition) }

    /// `concretePosition` as a 0…1 track fraction; 0 when the runtime isn't scrubbable.
    public var concreteFraction: Double { fraction(of: concretePosition) }

    private func fraction(of time: CMTime) -> Double {
        guard hasKnownDuration else { return 0 }
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite else { return 0 }
        return (seconds / CMTimeGetSeconds(currentDuration)).unitClamped
    }

    /// The committed seek as the bar draws it: the 0...1 fractions the playhead jumped between,
    /// plus the flight's identity. Live from the commit until the engine lands, nil while a
    /// gesture is still previewing (nothing is in flight yet) and whenever the runtime isn't
    /// scrubbable. Read by `ScrubDeltaPulse`, which sweeps the segment from `from` toward `to`,
    /// and by the concrete indicator's crossing, which animates on `id`.
    public var seekSpan: SeekSpan? {
        guard let flight, flight.stage != .previewing, hasKnownDuration else { return nil }
        let dur = CMTimeGetSeconds(currentDuration)
        let from = CMTimeGetSeconds(flight.played) / dur
        let to = CMTimeGetSeconds(flight.requested) / dur
        guard from.isFinite, to.isFinite else { return nil }
        return SeekSpan(id: flight.id,
                        delta: SeekDelta(from: from.unitClamped, to: to.unitClamped))
    }
    /// Whether the ENGINE is actively playing (vs paused): a mirror driven by its beats,
    /// so it necessarily LAGS: AVKit emits nothing until a re-buffer ends.
    ///
    /// NO user-facing surface reads it. Every transport surface (the play/pause glyph, the
    /// tvOS paused overlay, the chrome auto-hide timers) reads `desiredPlaying` instead:
    /// intent is synchronous and exact, the mirror is neither, and every attempt to paper
    /// over the gap in the UI (a scrub-resume suppression flag, a beat-pinning latch) turned
    /// into its own starvation bug inside a slow engine's settle window. What's left here is
    /// diagnostics: the Playback Lab dump and the tests that assert the engine's own view.
    public private(set) var isPlaying: Bool = false

    /// The user's TRANSPORT INTENT: what playback should be doing once the engine catches
    /// up. Written only by explicit transport commands (`setPlaying`), by starting playback,
    /// by the terminal beats that end a session, and by the engine-initiated resumes that
    /// restore this same intent after a stumble (`fallBackAfterFailedSwitch`, which resumes
    /// the outgoing stream when a track switch fails to load). Ordinary engine beats never
    /// touch it, and neither does scrub machinery: the drag's entry pause and the tvOS reducer's `.pause` effect are
    /// temporary holds on a still frame, and surviving them is exactly the point.
    ///
    /// Every scrub surface captures its resume intent from HERE. Capturing `isPlaying`
    /// instead was the bug: a second scrub inside the mirror's lag window read `false`, so its
    /// commit seeked without resuming and playback stuck on the pause the scrub itself had
    /// issued (usually from the second scrub after playback starts, all platforms).
    public private(set) var desiredPlaying: Bool = false

    // MARK: - Player chrome (P4)

    /// The playing item's title — surfaced in the player's top bar. Episodes
    /// prepend their episode number (e.g. `"2. Winter Is Coming"`) so the HUD reads
    /// which episode is playing; movies/SMB show the bare title. `itemTitle` itself
    /// stays unprefixed — the Now Playing info center wants the clean episode name in
    /// its title field, the show goes elsewhere.
    public var title: String {
        guard let episodeNumber else { return itemTitle }
        return "\(episodeNumber). \(itemTitle)"
    }

    /// Caption for the loading scrim. A transcode track switch reloads the stream and names
    /// the dimension it changes: "Switching audio · <track>" whenever an audio pick rides the
    /// reload, "Switching subtitles · <track or Off>" for a subtitle pick alone. A mid-stream
    /// stall over a live frame reads "Buffering"; a first play is "Loading video".
    public var loaderTitle: String {
        switch midSessionReload {
        case .some(let reload) where reload.isSubtitleOnly:
            return LoaderCaption.switchingSubtitles
        case .some:
            return LoaderCaption.switchingAudio
        case .none:
            return showsStallScrim ? LoaderCaption.buffering : LoaderCaption.loadingVideo
        }
    }

    /// The scrim's captions, named so the view's fallback and the tests
    /// reference one source instead of re-typing the user-facing strings.
    public enum LoaderCaption {
        public static let buffering = "Buffering"
        public static let switchingAudio = "Switching audio"
        public static let switchingSubtitles = "Switching subtitles"
        public static let loadingVideo = "Loading video"
    }

    public var loaderSubtitle: String? {
        guard let reload = midSessionReload else { return nil }
        if reload.isSubtitleOnly, let subtitle = reload.subtitle {
            return TrackPick.subtitle(subtitle.pick).displayName
        }
        return selectedAudioTrack?.displayName
    }

    /// Mid-stream stall (engine waiting for media while the user's intent is
    /// "playing") — drives the light buffering scrim over the frozen frame. See `StallDebounce`.
    private let stall: StallDebounce
    public var isStalled: Bool { stall.isStalled }

    /// True when the mid-stream stall scrim should show: stalled while the
    /// surface is live (`phase == .playing`). A stall during the first load
    /// keeps the heavy "Loading" scrim instead — same spot, different flavor.
    public var showsStallScrim: Bool { phase == .playing && isStalled }

    /// Whether engine-backed input (scrub, seek, track picks, play/pause) is accepted: a live
    /// stream, or a mid-session reload that will honor it through `pendingReload`. A cold start
    /// stays locked — nothing exists yet to merge into (no session, no track list, no duration).
    public var acceptsPlaybackCommands: Bool { phase == .playing || isMidSessionReload }

    /// Which menu a track switch/failure concerns — audio and (since PGS burn-in)
    /// subtitle switches share the same re-resolve + failure-scrim machinery, so
    /// this is the one seam between the two instead of two near-identical copies.
    public enum TrackPick: Equatable {
        case audio(AudioTrack)
        /// `nil` is Off — leaving an active burn-in for Off now re-resolves like any
        /// other subtitle pick (see `queueSubtitleReload`), so its failure needs a
        /// representable "requested" pick too. Off has no `TrackID` (the menu's Off row
        /// carries none either — `TrackMenuRowID.subtitlesOff`), hence `id` below.
        case subtitle(SubtitleTrack?)

        public var id: TrackID? {
            switch self {
            case .audio(let track): track.id
            case .subtitle(let track): track?.id
            }
        }
        public var displayName: String {
            switch self {
            case .audio(let track): track.displayName
            case .subtitle(let track): track?.displayName ?? "Off"
            }
        }
        /// The scrim title's noun ("Couldn't switch audio" / "…subtitles").
        public var kindLabel: String {
            switch self {
            case .audio: "audio"
            case .subtitle: "subtitles"
            }
        }
    }

    /// A transcode track switch that failed AFTER playback safely resumed on the
    /// previous track (the design's silent fallback). Drives the "Couldn't switch
    /// audio"/"…subtitles" scrim: `retryFailedTrackSwitch()` re-attempts the same
    /// pick, `dismissTrackSwitchFailure()` keeps the current one. Nil when no failed
    /// switch is pending. Fatal failures (engine lost mid-reload) never set this —
    /// they go through `phase = .failed` and the general error scrim.
    public struct TrackSwitchFailure: Equatable {
        /// The track the user asked for — the retry target.
        public let requested: TrackPick
        /// The track playback stayed on. Nil when the previous selection is unknown.
        public let fallback: TrackPick?

        /// The scrim a queued audio change owes when its reload didn't land: the pick is the
        /// retry target, its `previous` is what kept playing.
        init(audio change: PendingReload.AudioChange) {
            requested = .audio(change.pick)
            fallback = change.previous.map(TrackPick.audio)
        }

        /// The subtitle twin. Off is a representable pick on both sides.
        init(subtitle change: PendingReload.SubtitleChange) {
            requested = .subtitle(change.pick)
            fallback = change.previous.map(TrackPick.subtitle)
        }

        /// A burn-in the server accepted and then quietly declined to paint. `fallback` is
        /// the rollback target rather than the change's `previous`, which may itself be a
        /// burn-in there is no rolling back to.
        init(declined target: SubtitleTrack, fallback: SubtitleTrack?) {
            requested = .subtitle(target)
            self.fallback = fallback.map(TrackPick.subtitle)
        }

        /// "Couldn't switch audio" / "…subtitles".
        public var title: String { "Couldn't switch \(requested.kindLabel)" }

        /// What happened and what kept playing. Off has no source of its own to blame, so
        /// turning subtitles off is phrased as the user's intent. A subtitle switch with nothing
        /// to fall back to left subtitles off, which is what it says.
        public var message: String {
            if case .subtitle(nil) = requested {
                let kept = fallback.map(\.displayName) ?? "the previous track"
                return "Couldn't turn subtitles off. Playback kept \(kept). Nothing was lost."
            }
            let stayed = switch (requested, fallback) {
            case (_, let fallback?): "Playback stayed on \(fallback.displayName)"
            case (.subtitle, nil): "Subtitles stayed off"
            case (.audio, nil): "Playback continues on the previous track"
            }
            return "The \(requested.displayName) source didn't respond. \(stayed). Nothing was lost."
        }
    }
    public private(set) var trackSwitchFailure: TrackSwitchFailure?

    /// Re-attempt the failed switch with the same track.
    public func retryFailedTrackSwitch() async {
        guard let failure = trackSwitchFailure else { return }
        trackSwitchFailure = nil
        switch failure.requested {
        case .audio(let track): await selectAudioTrack(track)
        case .subtitle(let track): await selectSubtitleTrack(track)
        }
    }

    /// Keep the current (fallback) track and drop the failure scrim.
    public func dismissTrackSwitchFailure() {
        trackSwitchFailure = nil
    }

    /// User-selected playback speed (1.0 = normal). Drives the speed chip.
    public private(set) var playbackRate: Float = 1

    /// The engine session this view model is driving — `engine.load()`'s return value, and
    /// the ONE thing `handle` checks a beat against. An engine is reloadable in place, so the
    /// engine's own identity cannot answer "is this beat about the media I am playing now?":
    /// a reload keeps the engine, its stream and its buffered beats, and the outgoing
    /// media's callbacks stay live for seconds after the reload arms (a status KVO enqueued on
    /// the run loop, an inventory load mid-await, an armed watchdog).
    ///
    /// It replaces the flags this view model used to raise around a reload. Those
    /// were read where a beat is CONSUMED while being cleared on the reload's own timeline, so a
    /// beat the dying session published while a flag was up could take its MainActor turn after
    /// the flag came down and be honored as the live session's — on a reload that beat is a
    /// `.failed`, because the reload kills the outgoing encode job before the replacement
    /// resolves, and the error scrim lands over a reload that is buffering perfectly well.
    /// Nil before the first load and after a teardown: nothing to adopt.
    private var activeSession: LiveSession?

    private struct LiveSession {
        let id: PlaybackSessionID
        /// A RELOAD opened this session and it has not published a live beat yet. Set at the
        /// session transition, and only where the outgoing frame is frozen under the reload
        /// cover — a cold start and the auto-advance veil hold no frame — then consumed by the
        /// session's first `.playing`/`.paused` beat. It belongs to the session rather than to
        /// the phase: the fallback after a failed switch puts a superseded session back, and that
        /// session still owes its first beat whatever the phase did meanwhile.
        ///
        /// That beat carries two decisions a reload cannot make any other way. It takes the
        /// cover down: the reload force-resumes and the transport reconcile re-pauses it, so a
        /// reload made while PAUSED can go its whole life without ever publishing `.playing`, and
        /// the heavy cover then sits over a rendered, healthy frame forever. And it opens the
        /// session for reporting: the reload's replacement session has reported nothing yet, so
        /// with only `.playing` allowed to report a start, Jellyfin never learned the new session
        /// at all — no progress, no stop report, and the position the reload resumed at was
        /// never persisted.
        var awaitsFirstLiveBeat: Bool
    }

    /// The debug overlay's session diagnostics: the startup metric and the transcode delivery.
    /// See `SessionDiagnostics`.
    private let diagnostics: SessionDiagnostics
    public var startupMillis: Int? { diagnostics.startupMillis }
    public var transcodeDelivery: TranscodeDelivery? { diagnostics.transcodeDelivery }
    public var deliveryProbeExhausted: Bool { diagnostics.deliveryProbeExhausted }

    /// Set the playback speed and apply it to the live engine. Persists across
    /// pause/resume; re-applied to a fresh engine in `beginPlayback`.
    public func setPlaybackRate(_ rate: Float) async {
        playbackRate = rate
        if phase == .playing, !isExiting {
            showOnLockScreen(position: currentPosition, duration: currentDuration, playing: isPlaying)
        }
        await engine?.setRate(rate)
    }

    /// The lock screen extrapolates its clock from the last write at the rate it was given, so
    /// every write carries the picked speed.
    private func showOnLockScreen(position: CMTime, duration: CMTime, playing: Bool) {
        let speed = Double(playbackRate)
        nowPlaying.update(position: position, duration: duration,
                          rate: playing ? speed : 0, defaultRate: speed, title: itemTitle)
    }

    /// Chapter markers for what is playing: the server's for a Jellyfin movie or episode, and
    /// the file's own for a file from a share.
    public var chapters: [Chapter] {
        switch playingItem {
        case .movie(let d): return d.chapters
        case .episode(let d): return d.chapters
        case .series, .season: return []
        case .none: return fileChapters
        }
    }

    /// The codecs a transcode copies, and the channel count the engine reported for each audio
    /// stream of this film it has played, by stream index.
    private var transcodeCopiedAudio: Set<String> = []
    private var transcodeChannelsHeard: [Int: Int] = [:]

    /// The chapters of the file a file session plays: the ones its delivery read, else the ones
    /// the engine reads from a chapter track.
    private var fileChapters: [Chapter] = [] {
        didSet { recomputeChapterFractions() }
    }

    /// Chapter start fractions (0...1) of the current duration — the progress bars'
    /// tick positions on every platform. Empty until the duration is known.
    /// Cached, not computed-per-read: the scrubber body re-evaluates ~2 Hz off the
    /// periodic time observer, and this maps every
    /// chapter through a divide. Recomputed only when the chapter set (`playingItem`) or
    /// the duration actually changes — see `recomputeChapterFractions` / `applyDuration`.
    public private(set) var chapterFractions: [Double] = []

    private func recomputeChapterFractions() {
        let dur = CMTimeGetSeconds(currentDuration)
        guard dur > 0 else { chapterFractions = []; return }
        chapterFractions = chapters.map { ($0.start.fractionalSeconds / dur).unitClamped }
    }

    /// Sets `currentDuration` and refreshes the derived `chapterFractions` ONLY when the
    /// value actually changes. The duration lands once per asset and then repeats
    /// unchanged on every position beat (~2/s), so gating the recompute on a real change
    /// is what keeps this off the per-beat path. Every duration write goes through here.
    private func applyDuration(_ duration: CMTime) {
        guard duration != currentDuration else { return }
        currentDuration = duration
        recomputeChapterFractions()
    }

    /// The chapter holding `seconds`: the last one starting at or before it, or the first
    /// when the position is still before the first start. A non-finite position also
    /// answers the first — `CMTimeGetSeconds` reports NaN before the first frame lands.
    /// Nil without chapters. The one rule behind the scrub bubble's caption, the chapter menu's
    /// highlighted row and the row it opens on.
    public nonisolated static func chapter(in chapters: [Chapter], atSeconds seconds: Double) -> Chapter? {
        guard seconds.isFinite else { return chapters.first }
        return chapters.last { $0.start.fractionalSeconds <= seconds } ?? chapters.first
    }

    /// The id of the chapter the bar's virtual indicator sits in, so the chapter menu's
    /// highlight walks with a step or a swipe and lands with the commit, like the bar does.
    public var currentChapterID: Int? {
        Self.chapter(in: chapters, atSeconds: CMTimeGetSeconds(virtualPosition))?.id
    }

    /// The chapter containing `atSeconds`, formatted "Chapter N · Name" — the scrub
    /// bubble's caption on every platform. Nil when the item has no chapters.
    func chapterTitle(atSeconds: Double) -> String? {
        guard let current = Self.chapter(in: chapters, atSeconds: atSeconds) else { return nil }
        let number = "Chapter \(current.index + 1)"
        return PlayerMenu.shownName(of: current).map { "\(number) · \($0)" } ?? number
    }

    /// Seek to a chapter's start, at its full sub-second offset — a chapter with a
    /// fractional start rounded down would land up to ~1s early, inside the prior chapter.
    public func seekToChapter(_ chapter: Chapter) async {
        let seconds = chapter.start.fractionalSeconds
        // Transport-preserving: a paused chapter jump must stay paused, even when it lands
        // in a reload's force-resume.
        await commitSeek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }

    /// Optimistic transport toggle from the play/pause button and the remote (headset, Now
    /// Playing) toggle command. Flips to the opposite of the user's INTENT (`desiredPlaying`),
    /// never the engine mirror or the Now Playing rate: inside the mirror's lag window
    /// both can still read the pre-command value, so toggling
    /// off them did the exact opposite of what the press asked for.
    public func togglePlayPause() {
        setPlaying(!desiredPlaying)
    }

    /// Drive the transport to an explicit play state NOW so the play/pause glyph swaps on the
    /// tap itself, then command the engine. The next engine beat (.playing/.paused) confirms or
    /// corrects — `handle()` stays the source of truth; this only removes the tap→engine→beat
    /// round-trip from the button (play especially: AVPlayer emits no beat until its transport
    /// actually flips, hundreds of ms on a transcode).
    ///
    /// Shared by the button (`togglePlayPause`) AND the Now Playing remote commands so EVERY
    /// explicit transport intent lands the same way: a remote pause/play arriving in the
    /// scrub-commit window rewrites the intent every transport surface reads, so it shows on
    /// the press instead of waiting for a beat that AVKit never sends while paused.
    ///
    /// Spam-safe by the cancel-previous coalescing in `commandTransport`: a burst flips the glyph
    /// with every press (parity — instant, like the system player) but only the LAST intent is
    /// still alive to command the engine. The synchronous flip happens before any suspension, so
    /// intent order can't interleave.
    public func setPlaying(_ playing: Bool) {
        guard engine != nil else { return }
        // Same exit fence the scrub/seek surfaces carry: a Now Playing or lock-screen play
        // command can land inside the dismiss animation (the remote commands stay registered
        // until `stop()` clears them), and nothing downstream would stop it from
        // resuming audible playback under a player that is already sliding away.
        guard !isExiting else { return }
        desiredPlaying = playing
        isPlaying = playing
        commandTransport(engineShouldPlay)
    }

    /// The scrub's transient hold on the still frame. A gesture previewing a destination must
    /// freeze the picture, and that is NOT a transport intent — the user never asked to pause,
    /// so `desiredPlaying` stays exactly where it was and the glyph keeps drawing the truth.
    /// Written only by `beginScrubHold`/`endScrubHold`.
    private(set) var isHoldingStillFrame = false
    /// Counts `beginScrubHold` calls, including one that finds the hold already up: the newest
    /// gesture owns the hold, and a commit made under an older one leaves it alone.
    private var scrubHoldOwner: UInt64 = 0

    /// False while the player is still arriving on screen. A stream that is ready sooner stays
    /// paused under the loading cover: started then, the picture would run on a surface that is
    /// still moving.
    private var presentationHasSettled = false

    /// The player has finished arriving on screen, so whatever was held for it starts.
    func presentationSettled() {
        presentationHasSettled = true
        guard engineShouldPlay else { return }
        diagnostics.armStartupClock()
        commandTransport(true)
    }

    /// What the engine should be doing right now: the user's intent, minus any hold, once the
    /// player has arrived. The one derived quantity behind every transport command, which makes
    /// the invariant stateable — with no hold active and no command in flight, the engine's
    /// transport equals `desiredPlaying` — and unviolatable, because there is nothing left to
    /// replay.
    private var engineShouldPlay: Bool { desiredPlaying && !isHoldingStillFrame && presentationHasSettled }

    /// Freeze the picture under a scrub preview: the iOS drag's finger-down, the tvOS reducer
    /// entering `.swipeScrub`.
    public func beginScrubHold() {
        scrubHoldOwner += 1
        guard !isHoldingStillFrame else { return }
        isHoldingStillFrame = true
        commandTransport(engineShouldPlay)
    }

    /// The gesture ended without a commit: a cancel, or nothing to seek. A commit ends the hold
    /// itself (`commitSeek`). Idempotent.
    public func endScrubHold() {
        guard isHoldingStillFrame else { return }
        isHoldingStillFrame = false
        commandTransport(engineShouldPlay)
    }

    /// The ONE place the engine's transport is commanded. Cancel-previous, so whoever spoke last
    /// is the only voice still alive at the engine no matter which surface issued the command —
    /// a press, a scrub commit's reconcile, a still-frame hold's release. Two writers awaiting
    /// their own `play()`/`pause()` on separate unstructured tasks have no ordering at all: the
    /// slow one (an AVPlayer rate flip on a transcode) can land after the fast
    /// one and leave the engine playing under a paused glyph, which nothing self-heals because
    /// every transport surface draws from intent.
    ///
    /// Synchronous by design: the caller flips its state and returns, so nobody holds a
    /// suspension open across which a newer intent could interleave.
    private func commandTransport(_ playing: Bool) {
        transportTask?.cancel()
        transportTask = Task {
            // Re-read the engine at execution time: a pending command after stop() must no-op,
            // never reach the instance the caller happened to be holding before its await.
            guard !Task.isCancelled, let engine else { return }
            // A transport command must not reach an engine mid-reload: the item under it is
            // being replaced, and commanding through that window is the seek-wedge class.
            // Nothing is lost — `drainPendingReloads` re-commands from `engineShouldPlay`
            // once the last reload of the run has settled, which is where this command's
            // intent already lives. (The reload's own `loadAndPlay` tail runs BEFORE that
            // settle, so it is not the flush this relies on.)
            guard !isReloadingTranscode else { return }
            // The exit fence, re-checked here rather than at every caller: `beginExit()` is
            // synchronous MainActor work and can land after a resume was queued, and nothing
            // downstream stops an AVKit engine from restarting audio under a dismissing player.
            // A pause is always safe to deliver.
            guard !(playing && isExiting) else { return }
            if playing { await engine.play() } else { await engine.pause() }
        }
    }

    private let deviceProfileBuilder: DeviceProfileBuilder
    /// Every timer the player runs: the stall debounce, the keepalive, the delivery probe, the
    /// reload's resolve deadline, the seek-hold watchdog and the SMB resume throttle.
    private let clock: any Clock<Duration>
    /// `clock` read as time since this view model was built.
    private let elapsed: @Sendable () -> Duration
    /// Folds a burst of ±10s seek taps (iOS double-tap) or clicks (tvOS) into one seek.
    private let seekCommits: SeekCommitCoalescer
    /// The Jellyfin play session's reports, encode kill and keepalive. See `SessionReporter`.
    private let reporter: SessionReporter
    /// The server the session streams from; nil for a file, which reports to no one.
    private let server: JellyfinPlayback?
    private let engineFactory: @MainActor @Sendable () -> any PlaybackEngine
    private let audioSession: AudioSessionLease
    /// The local resume store SMB progress beats persist into. Injectable so tests read/write
    /// an isolated suite-backed store instead of `UserDefaults.standard`.
    private let fileResumeStore: FileResumeStore
    private var stateTask: Task<Void, Never>?
    /// The in-flight play/pause command — retargeted on every toggle so a tap
    /// burst coalesces to the last intent (see `togglePlayPause`).
    private var transportTask: Task<Void, Never>?
    private var resolved: ResolvedPlayback?
    /// The SMB path's subtitle rows the app draws itself: the text streams stored in the file,
    /// then the files beside it. `resolved` is nil there, so the Jellyfin machinery cannot build
    /// them. Set in `start(fileItem:)` and appended to the engine's inventory on every `.ready`
    /// beat, which would otherwise replace them.
    private var subtitleFileTracks: [SubtitleTrack] = []
    /// Server subtitle stream index → the id of the published menu row that renders it.
    /// Written with the menu in the `.ready` inventory beat; the only reader is the
    /// server-preferred default, which is expressed in STREAM indices while the rows are
    /// keyed by renderer. Empty on SMB/local and on the transcode path.
    private var subtitleRowIDsByStream: [Int: TrackID] = [:]
    /// The player was closed (`beginExit()`). Terminal: nothing reopens it, so a replay whose
    /// teardown the close landed in never starts its next item.
    private var isClosed = false
    /// The session's teardown, running or done. Every `stop()` joins it; `resetForReplay`
    /// clears it for the fresh session.
    private var stopping: Task<Void, Never>?
    /// The replay in flight (`retry()`, an episode handoff), which `close()` cancels and joins.
    private var replaying: Task<Void, Never>?
    /// The current teardown has drained the engines and deactivated audio. `resetForReplay`
    /// lowers it for the fresh session.
    private var teardownReleasedAudio = false
    /// The exit fence: the in-flight start path bails at its next checkpoint instead of
    /// resurrecting playback after dismissal or across a replay's teardown.
    private var isExiting: Bool { isClosed || stopping != nil }
    /// The newest start this view model has begun: the session generation it starts into, and
    /// whether its cold start is still executing. A replay can begin a start while the one it
    /// superseded is still suspended in its resolve, so every unwind a start owes — ending its
    /// audio, dropping the cold-start latch, raising its failure — is owed only while it is still
    /// the newest. Later than that it would land on the session that replaced it.
    private struct StartAttempt {
        let generation: Int
        var isCold: Bool
    }
    private var newestStart: StartAttempt?
    /// A cold start is executing. The HUD is live during loading, so a track pick could otherwise
    /// land in the sliver where `beginPlayback` is suspended (engine.load) and race it with a
    /// second resolve/engine.
    private var isStartingPlayback: Bool { newestStart?.isCold == true }

    /// Records a start into `generation`, which every entry reads before its first await: read
    /// after it, the generation would be that of whatever replaced the start.
    private func claimStart(_ generation: Int, cold: Bool) {
        newestStart = StartAttempt(generation: generation, isCold: cold)
    }

    /// No newer start has begun since the one into `generation`.
    private func isNewestStart(_ generation: Int) -> Bool { newestStart?.generation == generation }

    /// A start's failure reaches the surface only while its session is the one on screen. Once a
    /// teardown is running, a replay or the exit owns what the surface shows next.
    private func failStart(_ error: AppError, generation: Int) {
        guard isNewestStart(generation), stopping == nil else { return }
        surface = .failed(error)
    }

    private func endColdStart(_ generation: Int) {
        if isNewestStart(generation) { newestStart?.isCold = false }
    }
    /// Server language preferences were applied to this item's initial tracks —
    /// once per `start`, never on track-switch reloads or duplicate `.ready` beats.
    private var didApplyPreferredTracks = false
    /// The intent `phase == .loading` is covering, when an engine-reusing reload put it there
    /// rather than a cold start (see `Cover.reload`). Drives the loader caption, the scrim's
    /// flavour and `acceptsPlaybackCommands`.
    private var midSessionReload: PendingReload? {
        guard case .loading(.reload(let intent)) = surface else { return nil }
        return intent
    }
    public var isMidSessionReload: Bool { midSessionReload != nil }
    /// A reload is actually in flight, so input must merge into `pendingReload` instead of
    /// reaching an engine that is being swapped out from under it. Strictly narrower than
    /// `isMidSessionReload`: acceptance spans the tail, queueing must not — a seek arriving
    /// after the drain ended would merge with nothing left to spend it.
    private var isReloadingTranscode: Bool { reloadInFlight != nil }
    private var lastPosition: CMTime = .zero
    /// A scrub/seek commit in flight: `currentPosition` reads the committed target (or the
    /// engine's own forward projection off it), not the engine's stale clock, until the engine
    /// reports an OBSERVED one. See `SeekHold` and `publish(position:provenance:)`. Nil
    /// whenever no seek is outstanding.
    ///
    /// Read off the flight, which carries it (`SeekFlight.hold`): a committed or landing flight
    /// is one, and a preview may sit over one.
    private var seekHold: SeekHold? { flight?.hold }

    /// Ends the standing hold. The flight is the hold's meaning, so it cannot outlive it: every
    /// path that ends a hold — the engine landing, a failed phase, an abandoned reload, the
    /// watchdog — ends the flight too. A PREVIEW is the exception (the finger is still down,
    /// nothing has been dispatched): it stays, with nothing left under it for a cancel to hand
    /// back. `beginExit()` and `stop()` clear that one too.
    private func releaseSeekHold() {
        switch flight?.progress {
        case .committed, .landing: flight = nil
        case .previewing(.some): flight?.progress = .previewing(over: nil)
        case .previewing(.none), nil: break
        }
    }

    /// Ends a hold whose target no stream will play: the bar, the lock screen and the resume
    /// point go back to where the picture stayed. A hold on a seek the engine already took
    /// stands, landed or not: the old stream resumes on its way there, and its own beat ends it.
    private func handBackSeekHold() {
        if let hold = flight?.hold, hold.target == seekInEngine { return }
        if let flight, flight.hold != nil, flight.stage != .landing {
            lastPosition = flight.played
            currentPosition = flight.played
            showOnLockScreen(position: flight.played, duration: currentDuration, playing: engineShouldPlay)
        }
        releaseSeekHold()
    }

    /// The standing hold's silence budget — see `SeekHold.watchdog`. Nil whenever no hold
    /// stands. Armed by `commitSeek`, restarted by every beat in `handle(_:from:)`, and retired
    /// by `flight`'s `didSet` on every write that leaves no hold standing, which only the
    /// arming site would otherwise remember to do.
    private var seekHoldWatchdogTask: Task<Void, Never>?

    /// Cancellation is the whole supersession story: every restart cancels the standing task,
    /// and a cancelled task declines after its wait whether or not the sleep cut that
    /// wait short. Only a wait that RAN OUT ends the hold: a wait that threw, for cancellation
    /// or anything else, is not a budget that was spent.
    private func armSeekHoldWatchdog() {
        seekHoldWatchdogTask?.cancel()
        seekHoldWatchdogTask = Task { [weak self, clock] in
            do { try await clock.sleep(for: SeekHold.watchdog) } catch { return }
            guard !Task.isCancelled, let self else { return }
            // Releasing without a position, which is the whole difference between this exit and
            // `absorb`'s: there was no beat for the whole budget — that is the wedge — and the
            // last one there was carried the pre-seek clock the hold exists to keep off the
            // bar. Ending the flight with it is what unpins the tvOS full HUD.
            self.releaseSeekHold()
        }
    }

    /// The one seek in flight — gesture, commit and landing — or nil when the bar is settled.
    /// See `SeekFlight`. Every transition is a method below; nothing else writes it.
    public private(set) var flight: SeekFlight? {
        didSet {
            if flight?.stage != .previewing {
                isPreviewBubbleActive = false
                scrubPreviews.end()
            }
            if flight?.hold == nil {
                seekHoldWatchdogTask?.cancel()
                seekHoldWatchdogTask = nil
                seekInEngine = nil
            }
        }
    }
    /// The target of the last seek handed to the engine, while a hold stands. A hold on it is
    /// the engine's to end, even when a reload that was meant to replace the stream is refused.
    private var seekInEngine: CMTime?
    /// Monotonic flight ids. Never reset: identity has to survive a reload, a track switch
    /// and a `retry()` within one view model, or the bar could key an animation on a number it
    /// has already used.
    private var lastFlightID: UInt64 = 0
    private let nowPlaying: any NowPlayingUpdating
    private var itemTitle: String = ""
    /// HUD-only episode number prepended to `title` (e.g. `"2. <name>"`); nil for
    /// movies and SMB. Reset on every `start*` so an episode→movie swap clears it.
    private var episodeNumber: Int?

    // Transcode track switching: the server bakes one audio + only text subs
    // into a transcode, so switching tracks means re-resolving the stream around
    // a different source index. We keep the item + the current indices to rebuild.
    private var playingItem: ItemDetail?

    /// The playing item's artwork hue, once it has been derived — the colour the scrub bar
    /// paints its provisional elements in (see `PlayerViewModel.scrubAccent`). Nil means the bar
    /// stays its monochrome white, which is the pre-accent look.
    public var accentHSB: AccentHSB? { accent.hsb }
    private let accent: PlayerAccent

    /// The scene preview card above the scrub playhead during a continuous drag or swipe.
    /// Nil outside continuous scrubs and when the playing item has no preview source.
    public var scrubPreview: ScrubPreview? {
        isPreviewBubbleActive ? scrubPreviews.current : nil
    }
    /// Whether the floating preview bubble (timestamp, chapter, and optional thumbnail card) is
    /// live for the current scrub gesture. Flips off synchronously on `endScrubPreview()` /
    /// `cancelPreview()` / `commitSeek` so the timestamp and thumbnail always dismiss together
    /// even on items without trickplay.
    public private(set) var isPreviewBubbleActive = false
    /// Physical pixel height of the scrub preview card, used to pick an appropriate Jellyfin
    /// trickplay resolution using the item's actual aspect ratio. Defaults to Apple TV's 180 pt × 2x.
    public var previewTargetPixelHeight: Int = 360
    private let scrubPreviews = ScrubPreviewLoader()

    /// The id requested via `start(itemID:)`, kept so `retry()` can re-fetch when
    /// the original failure was the detail fetch itself (no `playingItem` yet).
    private var pendingItemID: ItemID?
    /// The restart intent ("Play from Beginning") of the CURRENT/most recent
    /// `start(itemID:)`/`start(item:)` call — kept so `retry()` replays the same
    /// intent instead of silently falling back to resume-from-saved-position on
    /// a failed restart. Set at the top of both entry points; reset with the rest
    /// of the per-session state in `stop()`.
    private var pendingFromBeginning = false
    /// The SMB resolve closure for the current local session (nil for Jellyfin), kept so
    /// `retry()` can replay the SMB path — which sets neither `playingItem` nor `pendingItemID`.
    private var fileResolve: (() async throws -> FilePlaybackItem)?
    /// Stops the SMB delivery and releases its reader when the current session ends (nil on
    /// every Jellyfin session). An orphaned delivery holds an SMB connection and a
    /// LAN-reachable file URL, so it must die with the session: `tearDownSMBBridge()` runs
    /// and clears it.
    private var fileCleanup: (@Sendable () async -> Void)?
    /// What the current file's delivery says of itself, for the debug panel. Nil on every
    /// Jellyfin session.
    private var fileDelivery: (facts: DeliveryFacts?, activity: @Sendable () async -> BridgeActivity?)?
    /// The active SMB/local session's resume-tracking state, folded into one value so the
    /// "reset the trust bit wherever the item id clears" invariant is STRUCTURAL: clearing
    /// the session (`clearSMBSession()`) drops the id, the trust bit, and the throttle clock
    /// together, and awaits the in-flight save — they can't drift apart. Nil for Jellyfin
    /// sessions (the server owns their resume) and until `start(fileItem:)` sets it.
    ///
    /// The SMB HTTP-bridge cleanup (`fileCleanup`) is deliberately NOT folded in: it's armed
    /// earlier (during resolve, before the id exists) and torn down later (in `stop()`, AFTER
    /// `engine.teardown()`, so the engine finishes reading the bridge), so a single-clear path
    /// couldn't reproduce its ordering — it keeps its own lifecycle above.
    private var fileSession: FileSessionState?
    private var currentAudioStreamIndex: Int?
    private var currentSubtitleStreamIndex: Int?

    /// What the NEXT engine-reusing reload must honor: a seek target, an audio pick, a
    /// subtitle pick, in any combination (see `PendingReload`). Every action taken during a
    /// reload merges here; `drainPendingReloads` spends it, one reload per standing intent.
    private var pendingReload = PendingReload()
    /// The intent the in-flight reload is honoring; nil when no reload runs. Also the
    /// drain's single-flight latch — a second caller sees it and leaves the running loop to
    /// pick up whatever it just merged.
    private var reloadInFlight: PendingReload?
    /// Bumped by `stop()`, so everything that suspends inside one session can tell that the
    /// session it belongs to is over. `isExiting` cannot answer that: `resetForReplay`
    /// (retry, and the auto-advance episode handoff) disarms the fence again for the fresh
    /// start, and a reload parked across that window would otherwise wake up and write the
    /// previous item's stream, picks and sidecar into the session that replaced it.
    private var sessionGeneration = 0

    /// Deadline for the re-resolve inside an engine-reusing reload (a track switch). That
    /// span shows the loading scrim with NO watchdog armed yet —
    /// the engine's load and stall deadlines only arm from `engine.play()` — so an unbounded
    /// resolve left the scrim up forever (tvOS field report, 2026-07-20).
    private static let reloadResolveDeadline: Duration = .seconds(15)

    /// Pre-warms a resumed or reloaded Jellyfin HLS stream at the target offset before AVPlayer
    /// asks for the fMP4 init segment.
    @ObservationIgnored private let warmTranscode: @Sendable (URL, Double) async -> Void
    @ObservationIgnored private let httpUserAgent: String?
    @ObservationIgnored private var transcodeWarmTask: Task<Void, Never>?

    init(
        deviceProfileBuilder: DeviceProfileBuilder,
        clock: any Clock<Duration>,
        server: JellyfinPlayback?,
        engineFactory: @escaping @MainActor @Sendable () -> any PlaybackEngine,
        audioSession: any AudioSessionControlling,
        nowPlaying: any NowPlayingUpdating,
        subtitleFetch: @escaping @Sendable (URL) async -> SubtitleFetchOutcome,
        warmTranscode: @escaping @Sendable (URL, Double) async -> Void = { _, _ in },
        httpUserAgent: String? = nil,
        fileResumeStore: FileResumeStore,
        openLog: DiagnosticsChannel
    ) {
        self.deviceProfileBuilder = deviceProfileBuilder
        self.clock = clock
        self.elapsed = clock.stopwatch()
        self.seekCommits = SeekCommitCoalescer(clock: clock)
        self.stall = StallDebounce(clock: clock)
        self.server = server
        self.engineFactory = engineFactory
        self.audioSession = AudioSessionLease(audioSession)
        self.nowPlaying = nowPlaying
        self.subtitleDisplay = SubtitleDisplay(fetch: subtitleFetch)
        self.warmTranscode = warmTranscode
        self.httpUserAgent = httpUserAgent
        let library = server?.library
        self.succession = EpisodeSuccession(
            fetchSegments: { (try? await library?.mediaSegments(for: $0)) ?? [] },
            fetchAdjacent: { (try? await library?.adjacentEpisodes(seriesID: $0, episodeID: $1)) ?? AdjacentEpisodes.none }
        )
        self.reporter = SessionReporter(playbackInfo: server?.info, clock: clock)
        self.diagnostics = SessionDiagnostics(clock: clock, openLog: openLog, fetchDelivery: { [info = server?.info] in
            await info?.transcodingDelivery(playSessionID: $0)
        })
        self.fileResumeStore = fileResumeStore
        // Through the session's own image pipeline: the image endpoints reject anonymous reads on
        // an auth-required server, and the pipeline carries the token. `maxWidth` is part of the
        // cache key, so the thumbnail an accent needs shares the store but no poster's entry.
        self.accent = PlayerAccent(fetchArtwork: { [server] item in
            guard let server, let ref = item.accentImageRef else { return nil }
            return await server.images.imageData(for: ref, session: server.session, maxWidth: ArtworkAccent.thumbnailMaxPixel)
        })
        subtitleDisplay.onFailed = { [weak self] document in
            self?.sidecarFailed(document)
        }
        subtitleDisplay.onStreamFailed = { [weak self] in
            self?.fileSubtitleFailed()
        }
        subtitleDisplay.onLanded = { [weak self] document in
            // A stale document — the selection has moved on — landed nothing anyone asked for.
            guard let self, let track = selectedSubtitleTrack, subtitleDocument(for: track) == document
            else { return }
            subtitleLanded(track)
        }
    }

    /// The one road by which a subtitle becomes what's on screen. Off, engine tracks and burn-ins
    /// land as they're applied; a sidecar lands when its renderer goes up.
    private func subtitleLanded(_ track: SubtitleTrack?) {
        landedSubtitle = track
        guard let pick = pendingSubtitlePick, pick.track == track else { return }
        pendingSubtitlePick = nil
        persistTrackSelection(.subtitles(languageCode: track?.languageCode))
    }

    /// The selected sidecar didn't land (a cold embedded track the server is still extracting
    /// outlasts the fetch timeout, or its bytes don't parse), so the selection goes back to what
    /// was on screen and the chip is told. The fallback is consumed: a restore that fails too
    /// ends at Off instead of trying again.
    private func sidecarFailed(_ document: SubtitleDocument) {
        guard subtitleDocument(for: selectedSubtitleTrack) == document else { return }
        // A burn-in is no fallback: the session a sidecar loads on no longer paints it.
        fallBack(to: landedSubtitle.flatMap { $0.isBurnedIn ? nil : $0 })
    }

    /// The selected subtitle of the file's own cannot be drawn, so the selection goes back to
    /// what was on screen before it was picked, as for a sidecar that failed.
    private func fileSubtitleFailed() {
        guard let failed = selectedSubtitleTrack, failed.id.fileStreamIndex != nil else { return }
        fallBack(to: subtitleBeforeFileSubtitle.flatMap { $0 == failed ? nil : $0 })
    }

    private func fallBack(to fallback: SubtitleTrack?) {
        pendingSubtitlePick = nil
        subtitleBeforeFileSubtitle = nil
        landedSubtitle = nil
        selectedSubtitleTrack = fallback
        currentSubtitleStreamIndex = Self.subtitleIndex(of: fallback)
        subtitleFetchFailureTick &+= 1
        announce(subtitleFailureAnnouncement)
        if let fallback, let stored = fallback.id.fileStreamIndex.flatMap({ fileSubtitles[$0] }) {
            subtitleDisplay.show(stored.lines, languageCode: fallback.languageCode)
            subtitleLanded(fallback)
        } else if let fallback, fallback.id.jellyfinStreamIndex == nil {
            Task { [engine] in await engine?.setSubtitleTrack(fallback) }
            subtitleLanded(fallback)
        } else {
            restoreSidecarSubtitle(fallback)
        }
    }

    isolated deinit {
        // Match the JellyfinSearchViewModel teardown discipline: the consumer
        // Task is stored on the VM, so cancel it on the MainActor before
        // release. The engine's stream finishes on teardown() (called from
        // stop()); cancelling here makes teardown immediate if stop() was
        // never reached.
        stateTask?.cancel()
        seekHoldWatchdogTask?.cancel()
        transcodeWarmTask?.cancel()
    }

    // MARK: - Skip segments & episode succession

    /// The playing item's skip segments and neighbors. See `EpisodeSuccession`.
    private let succession: EpisodeSuccession
    /// Previous/next episode in airing order (`.none` for movies and at the
    /// series' first/last episode). Source for the prev/next buttons + autoplay.
    var adjacentEpisodes: AdjacentEpisodes { succession.adjacentEpisodes }
    public var nextEpisode: Episode? { adjacentEpisodes.next }
    public var previousEpisode: Episode? { adjacentEpisodes.previous }
    /// Whether the playing item is episodic, so the prev/next transport is meaningful.
    public var supportsEpisodeNavigation: Bool { succession.supportsEpisodeNavigation }
    /// A natural end-of-video with nowhere to advance (a movie or a series finale), which
    /// closes the player instead of stranding a paused glyph on the final frame.
    public var playbackDidComplete: Bool { succession.playbackDidComplete }
    /// The actionable segment the playhead currently sits inside (intro/recap/
    /// outro), or nil. Computed off the position beats, so the overlay button
    /// tracks the playhead with no extra timer.
    var activeSegment: MediaSegment? {
        phase == .playing ? segmentUnderPlayhead : nil
    }
    /// Where the playhead is, whatever the phase: a seek made under a reload's scrim moves it
    /// while `activeSegment` reads nil.
    private var segmentUnderPlayhead: MediaSegment? {
        succession.activeSegment(atSeconds: CMTimeGetSeconds(currentPosition))
    }

    /// What the contextual overlay button offers right now, if anything: Skip for
    /// an intro/recap; Next Episode for an outro **only when a next episode
    /// exists** (otherwise the outro plays out and nothing shows).
    public enum SegmentPrompt: Equatable {
        case skip(MediaSegment)
        case nextEpisode(MediaSegment)
        /// The segment this prompt is for, independent of its action.
        public var segment: MediaSegment {
            switch self { case .skip(let s), .nextEpisode(let s): s }
        }
    }
    public var segmentPrompt: SegmentPrompt? {
        guard let segment = activeSegment, let action = segment.kind.playerAction else { return nil }
        switch action {
        case .skip: return .skip(segment)
        case .nextEpisode: return nextEpisode != nil ? .nextEpisode(segment) : nil
        }
    }
    /// The id of the segment the contextual prompt is for right now, or nil. The single
    /// source for the one-shot suppression key `segmentPromptGate` keeps, so the
    /// switch-on-`segmentPrompt` lives in one place.
    public var activeSegmentID: String? { segmentPrompt?.segment.id }
    /// The contextual button's one-shot and countdown. See `SegmentPromptGate`.
    @ObservationIgnored public private(set) lazy var segmentPromptGate = SegmentPromptGate(clock: clock) { [weak self] in self?.activeSegmentID }

    /// Seek just past the active intro/recap and keep playing.
    public func skipActiveSegment() async {
        guard let segment = activeSegment, segment.kind.playerAction == .skip else { return }
        // Same commit path as the chapter jump: transport-preserving (a reload's
        // force-resume is re-paused) and it arms the seek hold, so the bar shows the skip
        // destination instead of the intro's clock while the seek re-buffers.
        await commitSeek(to: CMTime(seconds: segment.endSeconds, preferredTimescale: 600))
    }

    /// Play the next episode now (the outro button, or the prev/next transport).
    public func playNextEpisode() async {
        guard let next = adjacentEpisodes.next else { return }
        await replacePlayback(with: next.id)
    }

    /// Play the previous episode now (the prev transport button).
    public func playPreviousEpisode() async {
        guard let previous = adjacentEpisodes.previous else { return }
        await replacePlayback(with: previous.id)
    }

    /// Whether a natural end-of-video should roll into the next episode: a next episode
    /// exists and the player is neither exiting nor already torn down. No-op for movies
    /// and finales. Read synchronously at `.ended` to capture the advance target and
    /// raise the loading veil before the paused scrim can flash.
    private var canAutoAdvance: Bool { !isExiting && adjacentEpisodes.next != nil }

    /// Tears the current session down and replays this same player surface with a
    /// different item — the in-player episode handoff. Reuses `retry()`'s reset
    /// sequence (closes the encode job, clears the per-session fences) so the new
    /// episode starts clean on the reused view model.
    private func replacePlayback(with id: ItemID) async {
        guard !succession.isAdvancing, !isExiting else { return }
        await succession.advance {
            await replay(origin: .advance) { await self.start(itemID: id) }
        }
    }

    /// Direct-play entry: fetch the item's detail, then play. The frosted reload
    /// cover stays up through the fetch (phase == .loading), so there's no separate
    /// spinner. Used when a screen has only the item id (an episode tapped in Home /
    /// Search / a library / a season list) — no detail screen in between.
    /// `fromBeginning` — see `start(item:fromBeginning:)`; threaded through once the
    /// detail fetch lands.
    func start(itemID: ItemID, fromBeginning: Bool = false) async {
        guard !isClosed else { return }
        let generation = sessionGeneration
        claimStart(generation, cold: false)
        diagnostics.armOpen()
        coverLoading()
        pendingItemID = itemID
        pendingFromBeginning = fromBeginning
        do {
            guard let server else { throw AppError.playback(.unsupportedFormat(reason: nil)) }
            var prefetchedResolve: Task<(ResolvedPlayback, DeviceCapabilities), any Error>?
            if fromBeginning {
                let builder = deviceProfileBuilder
                let diagnostics = diagnostics
                prefetchedResolve = Task { @MainActor in
                    let caps = await builder.build()
                    let resolved = try await diagnostics.timingResolve(route: { .jellyfin($0.method) }) { [server] in
                        try await Self.resolve(itemID, on: server, caps, nil, nil)
                    }
                    return (resolved, caps)
                }
            }
            let detail: ItemDetail
            do {
                detail = try await server.library.detail(for: itemID)
                try checkStillActive(generation: generation)
            } catch {
                prefetchedResolve?.cancel()
                throw error
            }
            await start(item: detail, fromBeginning: fromBeginning, prefetchedResolve: prefetchedResolve, generation: generation)
        } catch is CancellationError {
            // Exit raced the detail fetch — the view is gone; nothing to surface.
        } catch let error as AppError {
            failStart(error, generation: generation)
        } catch {
            Log.playback.error("item detail fetch failed: \(error.networkDiagnostic)")
            failStart(.unexpected("couldn't load item", underlying: AnySendableError(error)), generation: generation)
        }
    }

    /// `fromBeginning`: the context menu's explicit "Play from Beginning" — true
    /// starts at 0:00 regardless of any saved resume position. Defaulted so every
    /// existing tap-to-resume call site is unaffected. It threads into `startTime`,
    /// which every method resumes by SEEKING client-side on `.ready` (see
    /// `PlayerAssetFactory.asset(for:)`), so a restart is simply a nil start time.
    func start(item: ItemDetail, fromBeginning: Bool = false) async {
        await start(item: item, fromBeginning: fromBeginning, prefetchedResolve: nil, generation: sessionGeneration)
    }

    private func start(
        item: ItemDetail,
        fromBeginning: Bool,
        prefetchedResolve: Task<(ResolvedPlayback, DeviceCapabilities), any Error>?,
        generation: Int
    ) async {
        guard !isClosed else {
            prefetchedResolve?.cancel()
            return
        }
        diagnostics.armOpen()
        claimStart(generation, cold: true)
        defer { endColdStart(generation) }
        coverLoading()
        didApplyPreferredTracks = false
        pendingFromBeginning = fromBeginning
        playingItem = item
        // The chapter set just changed; refresh the derived fractions against whatever
        // duration is known (still the previous item's during an episode→episode swap —
        // the next duration beat corrects it, and an equal duration is already right).
        recomputeChapterFractions()
        let positionTicks: Int64
        let runtime: Duration?
        switch item {
        case .movie(let d):
            positionTicks = d.movie.userData.playbackPositionTicks
            runtime = d.movie.runtime
            itemTitle = d.movie.title
            episodeNumber = nil
        case .episode(let d):
            positionTicks = d.episode.userData.playbackPositionTicks
            runtime = d.episode.runtime
            itemTitle = d.episode.name
            episodeNumber = d.episode.indexNumber
        case .series, .season:
            prefetchedResolve?.cancel()
            failStart(.playback(.unsupportedFormat(reason: nil)), generation: generation)
            return
        }

        // Fire-and-forget alongside the resolve: best-effort, never gates playback.
        succession.load(for: item)
        accent.load(for: item)
        scrubPreviews.reset()

        do {
            // fromBeginning short-circuits straight to nil — identical to the "no
            // saved position" case below, so an unwatched item behaves exactly the
            // same under either flag value (nothing to guard: they're the same call).
            let resumeTime = fromBeginning
                ? nil
                : ResumePolicy.resumeStartTime(positionTicks: positionTicks, runtime: runtime)
            try await beginPlayback(
                item: item,
                startTime: resumeTime,
                audioStreamIndex: nil,
                subtitleStreamIndex: nil,
                activateAudio: true,
                prefetchedResolve: prefetchedResolve,
                generation: generation
            )
        } catch {
            // A start a replay superseded unwinds nothing: the audio session and the phase
            // belong to the start that replaced it, which has activated the one and set the other.
            guard isNewestStart(generation) else { return }
            switch error {
            case is CancellationError:
                // Exit raced the start path. stop() owns the real teardown; just make
                // sure the audio session isn't left active if stop() completed before
                // activate() did (deactivate is idempotent).
                break
            case let error as AppError:
                failStart(error, generation: generation)
            default:
                // A non-AppError reaching here is genuinely unexpected (resolve()
                // already maps its failures to AppError). Log it and preserve the
                // underlying error in diagnostics instead of mislabeling it as a
                // network problem.
                Log.playback.error("playback start failed (unmapped): \(error.networkDiagnostic)")
                failStart(.unexpected("playback start failed", underlying: AnySendableError(error)), generation: generation)
            }
            await audioSession.deactivate()
        }
    }

    private func activateAudioSession() async throws {
        do {
            try await audioSession.activate()
        } catch {
            // An audio-session config failure is not a connectivity problem;
            // map it to a distinct case and log the real error so on-device
            // failures leave a trail (the bare AVAudioSession NSError is not
            // an AppError, so it would otherwise fall into the generic catch
            // and be mislabeled as "Couldn't reach the file").
            Log.playback.error("audio session activate failed: \(error.networkDiagnostic)")
            throw AppError.playback(.audioSessionFailed)
        }
    }

    private func cancelTranscodeWarmup() {
        transcodeWarmTask?.cancel()
        transcodeWarmTask = nil
    }

    private func warmResumedTranscode(for resolved: ResolvedPlayback, generation: Int) async throws {
        cancelTranscodeWarmup()
        guard resolved.method == .transcode,
              let startTime = resolved.startTime
        else { return }
        let seconds = CMTimeGetSeconds(startTime)
        guard seconds.isFinite, seconds > 0 else { return }
        let warm = warmTranscode
        let url = resolved.url
        let task = Task { await warm(url, seconds) }
        transcodeWarmTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if transcodeWarmTask == task { transcodeWarmTask = nil }
        try checkStillActive(generation: generation)
    }

    /// SMB/local presentation entry: raise the loading veil, resolve the
    /// `FilePlaybackItem` (Keychain + sidecar subs) off the tap, then delegate to
    /// `start(fileItem:)`. The resolve is the long off-tap step — the analog of the
    /// Jellyfin `start(itemID:)` detail fetch — so a failure here lands on the same
    /// failure scrim instead of silently no-op'ing the video.
    ///
    /// Delegation, not duplication: `start(fileItem:)` owns the `isStartingPlayback`
    /// guard and the real `loadAndPlay`. Audio-session activation overlaps the file
    /// resolve so both finish before the engine starts.
    func start(resolvingFile resolve: @escaping () async throws -> FilePlaybackItem) async {
        guard !isClosed else { return }
        let generation = sessionGeneration
        claimStart(generation, cold: false)
        diagnostics.armOpen()
        coverLoading()
        // Kept so the failure scrim's "Try again" can replay the SMB path (retry() otherwise
        // reads only the Jellyfin playingItem/pendingItemID, which this path never sets).
        fileResolve = resolve
        do {
            async let audioActivation: Void = activateAudioSession()
            let item: FilePlaybackItem
            do {
                item = try await diagnostics.timingResolve(route: { _ in .smb }, resolve)
            } catch {
                try await audioActivation
                throw error
            }
            // Superseded during the resolve: `fileCleanup` is the replacement's slot now, so this
            // bridge is reaped here, and nothing of this start is written.
            guard isNewestStart(generation) else {
                await item.cleanup()
                _ = try? await audioActivation
                return
            }
            // Stash the bridge cleanup BEFORE the exit fence below: `resolve()` already
            // started the bridge, and `checkStillActive()` throws when a
            // dismissal landed in the resolve window (the common exit case). Stashing here
            // means the live bridge is reachable — the `stop()` backstop (`runPlayer` always
            // runs it) reads this property — instead of being dropped un-reaped. `start(fileItem:)`
            // re-stashes the same value; idempotent.
            fileCleanup = item.cleanup
            try await audioActivation
            // The resolve is the off-tap window an exit usually lands in — bail before
            // delegating so a dismissed player can't start audio.
            try checkStillActive(generation: generation)
            await start(fileItem: item, audioActivated: true, generation: generation)
        } catch {
            guard isNewestStart(generation) else { return }
            switch error {
            case is CancellationError:
                // Exit raced the resolve — the view is gone. Reap the bridge we just stashed:
                // if `stop()` already ran (`runPlayer` ending the session during the resolve), it
                // reaped nothing — `fileCleanup` was still nil then — and won't run again, so the
                // bridge would strand. `tearDownSMBBridge()` is idempotent
                // (nil-before-await), so it's safe even if a concurrent `stop()` also reaps it.
                break
            case let error as AppError:
                failStart(error, generation: generation)
            default:
                Log.playback.error("SMB resolve failed: \(error.networkDiagnostic)")
                failStart(.unexpected("couldn't load file", underlying: AnySendableError(error)), generation: generation)
            }
            await tearDownSMBBridge()
            // Deactivate on every exit/failure path (idempotent), including if `stop()` completed
            // before `audioActivation` did.
            await audioSession.deactivate()
        }
    }

    /// SMB entry: play a file by building a `PlayableAsset` directly, with no Jellyfin
    /// resolve, no `mediaSourceID`/`playSessionID` and no progress reporting. The caller
    /// resolves everything first (the local delivery URL, sibling subtitle URLs), so the VM
    /// stays decoupled from the SMB layer.
    ///
    /// `resolved` deliberately stays nil: the beat handler's `if let resolved`
    /// blocks then skip all Jellyfin reporting, so a local session never reports
    /// progress to a server it has none of.
    func start(fileItem: FilePlaybackItem) async {
        await start(fileItem: fileItem, audioActivated: false, generation: sessionGeneration)
    }

    private func start(fileItem: FilePlaybackItem, audioActivated: Bool, generation: Int) async {
        guard !isClosed else { return }
        claimStart(generation, cold: true)
        defer { endColdStart(generation) }
        coverLoading()
        itemTitle = fileItem.title
        episodeNumber = nil
        // No Jellyfin item: skip resolve, DeviceProfile, keepalive, segments, and
        // neighbor lookups (all server features). `resolved` stays nil.
        //
        // Stashed up front (before the first throw point): the resolver already started the
        // bridge, so ANY failure below — audio-session, an exit-during-load fence, or the load
        // itself — must be able to tear it down. `stop()` is the backstop (`runPlayer` always
        // calls it); the `.failed` catches below clean up explicitly for the no-exit failures.
        fileCleanup = fileItem.cleanup
        fileDelivery = (fileItem.delivery, fileItem.bridgeActivity)
        fileChapters = fileItem.chapters
        if let bucket = fileItem.previewBucket, let frame = fileItem.previewFrame {
            scrubPreviews.configureFile(
                aspectRatio: fileItem.previewAspectRatio ?? (16.0 / 9.0),
                supportsWarmup: fileItem.delivery?.bridgedBecause != nil,
                bucket: bucket,
                frame: frame
            )
        } else {
            scrubPreviews.reset()
        }
        emptyStretchWatch = Task { [weak self] in
            for await stretches in fileItem.emptyStretches() {
                guard let self else { return }
                emptyStretches = stretches
                // The engine's own beats come half a second apart, and the picture stands
                // still for as long as playback is in a stretch. A millisecond in, so the
                // beat's position reads inside the stretch however its start rounds.
                await engine?.beat(at: stretches.map {
                    CMTime(seconds: ($0.start + .milliseconds(1)) / .seconds(1), preferredTimescale: 1_000_000)
                })
            }
        }
        // The local-resume session: progress beats + stop()'s final write persist positions
        // under `itemID` (exactly where the resolver's startTime came from).
        fileSession = FileSessionState(resumeKey: fileItem.resumeKey)
        do {
            if !audioActivated {
                try await activateAudioSession()
            }
            try checkStillActive(generation: generation)
            // The rows go up now, before the engine's inventory lands on `.ready`.
            subtitleURLs = fileItem.subtitleURLs
            fileSubtitles = Dictionary(fileItem.fileSubtitles.map { ($0.stream, $0) }) { first, _ in first }
            subtitleFileTracks = PlayerTrackMenus.fileSubtitleTracks(fileItem.fileSubtitles)
                + PlayerTrackMenus.externalSubtitleTracks(urls: fileItem.subtitleURLs, labels: fileItem.subtitleLabels)
            availableSubtitleTracks = subtitleFileTracks
            let asset = PlayerAssetFactory.asset(for: fileItem)
            try await loadAndPlay(asset, reusingEngine: false, generation: generation)
        } catch {
            // Superseded: the bridge slot, the audio session and the phase are the replacement's.
            guard isNewestStart(generation) else { return }
            switch error {
            case is CancellationError:
                // Exit fence: the player is dismissing, so `stop()` (`runPlayer`'s backstop) owns
                // the bridge teardown — don't race it here.
                break
            case let error as AppError:
                failStart(error, generation: generation)
                await tearDownSMBBridge()
            default:
                Log.playback.error("SMB playback start failed (unmapped): \(error.networkDiagnostic)")
                failStart(.unexpected("playback start failed", underlying: AnySendableError(error)), generation: generation)
                await tearDownSMBBridge()
            }
            await audioSession.deactivate()
        }
    }

    /// Invokes + clears the SMB bridge cleanup exactly once. Nil'ing before the await makes it
    /// idempotent against the racing `stop()`/`tearDownEngine()` sites; a no-op on Jellyfin.
    private func tearDownSMBBridge() async {
        fileDelivery = nil
        emptyStretchWatch?.cancel()
        emptyStretchWatch = nil
        emptyStretches = []
        if let cleanup = fileCleanup {
            fileCleanup = nil
            await cleanup()
        }
    }

    /// Persists the current SMB position at most every ~10s — the local mirror of the
    /// Jellyfin progress-report cadence, shared by the `.playing` and `.paused` beat arms.
    /// Fire-and-forget into the store actor so a beat never blocks on UserDefaults.
    private func saveSMBResumeThrottled() {
        guard let session = fileSession else { return }
        let now = elapsed()
        if let last = session.lastResumeWrite, now - last < .seconds(10) { return }
        fileSession?.lastResumeWrite = now
        let position = currentPosition
        let duration = hasKnownDuration ? currentDuration : nil
        let resumeKey = session.resumeKey
        let previous = session.resumeSaveTask
        fileSession?.resumeSaveTask = Task {
            await previous?.value
            await fileResumeStore.save(position: position, duration: duration, for: resumeKey)
        }
    }

    /// The single teardown path for the SMB resume session: nils the whole value — dropping
    /// the id, the trust bit, and the throttle clock together — BEFORE awaiting the in-flight
    /// save, so a concurrent throttled beat can't spawn a new save during the await and the
    /// terminal write that follows at the call site (`stop()` saves, `.ended` clears) can't be
    /// outrun by a stale one. Idempotent: a nil session is a no-op. The caller captures the id
    /// it needs FIRST, since this clears it. (The SMB bridge cleanup is separate — see
    /// `tearDownSMBBridge`; it's torn down after engine teardown, not with the session.)
    private func clearSMBSession() async {
        guard let session = fileSession else { return }
        fileSession = nil
        await session.resumeSaveTask?.value
    }

    /// Resolve + load + play. Shared by first play (`start`) and a transcode
    /// track switch (`drainPendingReloads`). On the transcode path the menus
    /// are sourced from the server's full track list, since the HLS manifest
    /// only carries the single chosen rendition.
    private func beginPlayback(
        item: ItemDetail,
        startTime: CMTime?,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        reusingEngine: Bool = false,
        activateAudio: Bool = false,
        prefetchedResolve: Task<(ResolvedPlayback, DeviceCapabilities), any Error>? = nil,
        superseding: PlaybackSessionID? = nil,
        generation: Int
    ) async throws {
        do {
            try checkStillActive(generation: generation)
        } catch {
            prefetchedResolve?.cancel()
            throw error
        }
        let resolved: ResolvedPlayback
        let caps: DeviceCapabilities
        if reusingEngine {
            prefetchedResolve?.cancel()
            caps = await deviceProfileBuilder.build()
            let selection = streamSelection(
                for: item,
                audioStreamIndex: audioStreamIndex,
                subtitleStreamIndex: subtitleStreamIndex
            )
            // A reload holds the "Buffering" scrim through this call with no watchdog
            // armed yet (see `reloadResolveDeadline`) — bound it, so a wedged
            // negotiation becomes the ordinary fallback (old stream resumes, the
            // failure is loud, the next scrub retries) instead of a stuck scrim.
            let resolveStart = elapsed()
            resolved = try await Self.withDeadline(Self.reloadResolveDeadline, on: clock) { [server] in
                try await Self.resolve(item.id, on: server, caps, startTime, selection)
            }
            // The second leg of the boundary trail (see `performTranscodeReload`): how long the
            // server took to hand back a replacement stream, and which play session it opened.
            Log.playback.info(
                """
                reload resolve: \(SessionDiagnostics.millis(self.elapsed() - resolveStart), privacy: .public)ms \
                playSession=\(resolved.playSessionID, privacy: .public)
                """
            )
        } else {
            let resolveStream: () async throws -> (ResolvedPlayback, DeviceCapabilities) = {
                if let prefetchedResolve {
                    return try await withTaskCancellationHandler {
                        try await prefetchedResolve.value
                    } onCancel: {
                        prefetchedResolve.cancel()
                    }
                }
                let builtCaps = await self.deviceProfileBuilder.build()
                let selection = self.streamSelection(
                    for: item,
                    audioStreamIndex: audioStreamIndex,
                    subtitleStreamIndex: subtitleStreamIndex
                )
                let negotiated = try await self.diagnostics.timingResolve(route: { .jellyfin($0.method) }) { [server = self.server] in
                    try await Self.resolve(item.id, on: server, builtCaps, startTime, selection)
                }
                return (negotiated, builtCaps)
            }
            if activateAudio {
                async let audioActivation: Void = activateAudioSession()
                do {
                    (resolved, caps) = try await resolveStream()
                } catch {
                    try await audioActivation
                    throw error
                }
                try await audioActivation
            } else {
                (resolved, caps) = try await resolveStream()
            }
        }
        // The critical fence: resolve is the long network call, so this is where an
        // exit-during-loading usually lands. Bail BEFORE building an engine.
        try checkStillActive(generation: generation)
        self.resolved = resolved
        if let server {
            let itemID = item.id
            let sourceID = resolved.mediaSourceID
            let sets = item.trickplay[sourceID] ?? []
            scrubPreviews.configureJellyfin(itemID: itemID, mediaSourceID: sourceID, sets: sets) { width, index in
                await server.images.trickplayTileData(
                    itemID: itemID, mediaSourceID: sourceID, width: width, index: index, session: server.session
                )
            }
        }
        subtitleURLs = resolved.subtitleStreamURLs   // Jellyfin: index → authed VTT URL
        reporter.begin(session: resolved)
        currentAudioStreamIndex = audioStreamIndex ?? resolved.defaultAudioStreamIndex
        // Carries the user's choice across audio switches (none stays none, a
        // chosen sub stays chosen). On FIRST play the preference application
        // below/at-.ready may seed it from the server default — text subs only,
        // so nothing is ever auto-burned-in (image subs never reach the menus).
        currentSubtitleStreamIndex = subtitleStreamIndex
        if resolved.method == .transcode {
            populateTranscodeMenus(from: resolved, support: caps.avPlayer)
            // First play only (a track switch carries the user's own choice):
            // surface the subtitle Jellyfin computed from the user's language +
            // mode preferences. The audio default is already honored above via
            // `resolved.defaultAudioStreamIndex` — the server bakes it in.
            if !didApplyPreferredTracks {
                didApplyPreferredTracks = true
                await applyTranscodeDefaultSubtitle(from: resolved)
            }
        } else {
            // Direct-play: embedded tracks only arrive with the engine's .ready, but
            // external sidecar subs are already known here — surface them so the
            // subtitles chip works while the stream buffers. .ready replaces this
            // with the full engine inventory + the same external append.
            availableSubtitleTracks = PlayerTrackMenus.externalSubtitleTracks(from: resolved)
        }

        // Resumed and reloaded HLS transcodes pre-warm the target segment before AVPlayer asks for
        // `-1.mp4`, avoiding Jellyfin's double-ffmpeg kill-and-restart (jellyfin/jellyfin#18758).
        try await warmResumedTranscode(for: resolved, generation: generation)

        let asset = PlayerAssetFactory.asset(for: resolved, httpUserAgent: httpUserAgent)
        try await loadAndPlay(asset, reusingEngine: reusingEngine,
                              superseding: superseding, generation: generation)
    }

    /// Describes the explicit track picks for a re-resolve, or nil to let the server
    /// choose (first play, and an episode swap — which arrives with no picks and a
    /// `resolved` still pointing at the previous episode).
    ///
    /// The media source id comes from the session being replaced: the server only
    /// honors stream indices that are sent alongside the source they index into, so
    /// a selection built without one would be dropped server-side. That also means a
    /// selection is only ever valid for the SAME item, hence the id check.
    private func streamSelection(
        for item: ItemDetail,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?
    ) -> StreamSelection? {
        guard audioStreamIndex != nil || subtitleStreamIndex != nil,
              let current = resolved, current.itemID == item.id.rawValue
        else { return nil }
        // An image subtitle can only arrive painted into the video, which rules out a
        // stream copy — the selection carries that so the request can say so.
        let burnsIn = subtitleStreamIndex.map { index in
            current.mediaStreams.contains {
                $0.kind == .subtitle && $0.index == index && $0.isImageSubtitle
            }
        } ?? false
        return StreamSelection(
            mediaSourceID: current.mediaSourceID,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex,
            burnsInSubtitle: burnsIn
        )
    }

    /// Races `operation` against a deadline on `clock`; a miss throws
    /// `.network(.timedOut)` (the standard "server took too long" surface) and
    /// cancels the operation. The bound is COOPERATIVE: the task group awaits the
    /// cancelled loser on exit, so an operation that ignores cancellation delays the
    /// timeout until it unblocks — fine for the URLSession-backed resolve (cancellation-
    /// aware end to end), but don't reach for this around uncancellable work.
    private static func withDeadline<T: Sendable>(
        _ deadline: Duration,
        on clock: any Clock<Duration>,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await clock.sleep(for: deadline)
                throw AppError.network(URLError(.timedOut))
            }
            // First child to finish wins — a timeout throws out of `next()`, and the
            // loser is cancelled either way.
            guard let first = try await group.next() else {
                throw AppError.network(URLError(.timedOut))
            }
            group.cancelAll()
            return first
        }
    }

    /// (Re)build or reuse the engine for `asset`, load, fence, and play —
    /// the shared tail of every play path. `beginPlayback` (Jellyfin) and
    /// `start(fileItem:)` (SMB) both end here, so the engine lifecycle (subscription,
    /// Now Playing wiring, load-failure teardown, rate
    /// re-apply) lives in exactly one place.
    private func loadAndPlay(
        _ asset: PlayableAsset,
        reusingEngine: Bool,
        superseding: PlaybackSessionID? = nil,
        generation: Int
    ) async throws {
        // Only a fresh session, the user opening an item, makes starting playback the intent
        // to play. A reload resumes because the decoder has to be told to run, so it inherits
        // the standing intent: a lock-screen pause issued mid-reload survives it.
        let isFreshSession = !reusingEngine

        let engine: any PlaybackEngine
        let rebuilt: Bool
        // Reloading on the live AVPlayer keeps its video layer mounted, so the surface holds
        // the last frame through a transcode track switch.
        if reusingEngine, let existing = self.engine {
            engine = existing
            rebuilt = false
        } else {
            rebuilt = true
            engine = engineFactory()
            engineSlot.install(engine)
            subscribe(to: engine)
            nowPlaying.configure(
                // Transport-preserving: a paused lock-screen scrub must not come back
                // playing when it lands in a reload's force-resume.
                onSeek: { [weak self] time in Task { await self?.commitSeek(to: time) } },
                // Route through setPlaying (not engine.play/pause directly) so a remote command
                // clears any pending scrub latch — otherwise it's swallowed and the glyph sticks.
                onPlay: { [weak self] in self?.setPlaying(true) },
                onPause: { [weak self] in self?.setPlaying(false) },
                onToggle: { [weak self] in self?.togglePlayPause() }
            )
        }

        do {
            // Exit can land inside the swap's audio cut. Checked here, inside the teardown
            // path, so a replacement that was installed for a player already dismissing is
            // torn down with its subscription rather than left resident until `stop()`.
            try checkStillActive(generation: generation)
            // The load's return value IS the boundary: from here on this is the only session
            // whose beats this view model adopts, and everything the media it replaced still
            // has in flight is stamped with a session that no longer matches.
            let loadStart = elapsed()
            let opened = try await engine.load(asset)
            // The reload trail, and the only place it is emitted: a session transition is
            // the one event every silent failure in this path has in common, and it is a fact
            // about the load rather than about whatever beat happens to arrive later. A
            // seek that never reloads never prints one — which is the whole point of
            // putting the line here instead of at a beat that may or may not come.
            Log.playback.info(
                """
                playback session \(superseding?.description ?? self.activeSession?.id.description ?? "none", privacy: .public) → \
                \(opened.description, privacy: .public) \
                origin=\(isFreshSession ? "fresh" : "reload", privacy: .public) \
                engine=\(rebuilt ? "rebuilt" : "reused", privacy: .public) \
                at=\(CMTimeGetSeconds(asset.startTime ?? .zero), format: .fixed(precision: 1), privacy: .public)s \
                load=\(SessionDiagnostics.millis(self.elapsed() - loadStart), privacy: .public)ms \
                playSession=\(self.resolved?.playSessionID ?? "—", privacy: .public)
                """
            )
            // A frozen surface at the session boundary IS the reload: `performTranscodeReload`
            // froze the outgoing frame under the cover, and only this session's first live beat
            // can take it back down.
            activeSession = LiveSession(id: opened, awaitsFirstLiveBeat: surfaceFrozen)
            // Last fence before audio starts: an exit that landed during load must
            // not be answered with play() on a player that's already dismissed.
            try checkStillActive(generation: generation)
        } catch {
            // A load failure (or an exit mid-load) must not leave the engine + its
            // state subscription dangling: tear down before propagating, so
            // start()/the reload drain surface .failed with no leaked Task and
            // no open AsyncStream. (Idempotent vs a stop() that already tore down.) The bridge
            // goes with the engine: nothing consumes the stream, so the orphaned listener + its
            // SMB connection must not outlive the failed load.
            await tearDownEngine()
            await tearDownSMBBridge()
            await reporter.stopEncodingIfNeeded()
            throw error
        }
        if isFreshSession { desiredPlaying = true }
        // Starting a stream supersedes any transport command still queued on the channel: a
        // pause armed before this load must not land on the engine it is about to start.
        transportTask?.cancel()
        if presentationHasSettled {
            // Stopwatch anchor: recorded at dispatch with the engine that will play, consumed by
            // this session's first `.playing` beat in `handle(_:)` — see `startupMillis`.
            diagnostics.armStartupClock()
            await engine.play()
        }
        // A freshly-built engine starts at 1.0×, so the chosen speed is applied again.
        // Guarded on identity: a stop can interleave and tear this engine down while the
        // await above was suspended, and setRate must not reach a torn-down engine.
        if playbackRate != 1, self.engine === engine {
            await engine.setRate(playbackRate)
        }
        // A pause issued while the `play()` above was in flight (lock screen, Now Playing,
        // the transport button) travels on its own task and has no ordering against it, so
        // the new engine is commanded from the standing intent once more.
        // New engines only: a REUSED engine belongs to a reload, whose transport the drain
        // reconciles from intent once the run has settled, and this line runs before that
        // settle.
        if rebuilt, !desiredPlaying, self.engine === engine {
            await engine.pause()
        }
    }

    /// Cancels the engine's state subscription and tears the engine down, clearing
    /// the reference. The teardown with no session report and no UI reset: a load failure's,
    /// and the first half of `stop()`'s. Idempotent vs a racing `stop()`.
    private func tearDownEngine() async {
        diagnostics.reset()
        stateTask?.cancel()
        stateTask = nil
        // No engine, no session: a beat that survives the cancellation below belongs to media
        // this view model no longer has any surface for.
        activeSession = nil
        await engineSlot.drain()
    }

    /// THE exit hand-off, and the only urgent part of leaving: everything else rides the
    /// close animation out (see `PlayerView.exitPlayer`, and `stop()` when `runPlayer` ends).
    ///
    /// Synchronous so it fences before the async `stop()` gets a MainActor turn: an
    /// in-flight `start()` resuming in between can't slip past a checkpoint and build/play
    /// an engine for a player that's already going away. Then, in order: hold the last
    /// frame (the surface freeze survives the engine stopping under it, so the card slides
    /// out on a frame instead of black), and pause on the spot, because the engine lives on
    /// for the whole close animation and its audio must not. The engine call is unstructured
    /// on purpose: no caller's cancellation may cut the pause short.
    ///
    /// Idempotent, because the close button fences here AND the presenter fences again on
    /// `dismiss()`, and a session only ends once. Terminal: it closes the player for good.
    public func beginExit() {
        guard !isClosed else { return }
        isClosed = true
        cancelTranscodeWarmup()
        seekCommits.cancel()
        freezeVideoSurface()
        // The seek is over too: `seek(to:)` and `commitSeek` both fence on `isExiting`, so
        // nothing can land this flight any more — and the surfaces stay mounted for the whole
        // slide-out, which without this carries a scrub bar and a timestamp bubble out of the
        // screen with them. (`stop()` clears it as well, but `runPlayer` only runs that at the
        // END of the dismissal.)
        flight = nil
        stall.clear()
        isHoldingStillFrame = false
        // A transport command armed just before the fence is still pending its hop to the
        // engine; `setPlaying`'s guard only covers commands that arrive after. The task
        // re-checks `Task.isCancelled` before it touches the engine, so cancelling here
        // is what stops an in-flight play from resuming audio into the dismissal.
        transportTask?.cancel()
        transportTask = nil
        let engine = engine
        Task { await engine?.pause() }
    }

    /// The destination a coalesced seek burst has accumulated, nil when none is pending. A surface
    /// bases the next tap's delta on it rather than the lagging live position.
    public var pendingSeekTarget: Double? { seekCommits.pending }

    /// Accumulates `seconds` into the pending seek burst and commits ONE `commitSeek` after the
    /// taps settle: per-tap seeks thrash a transcode and wedge the player. `settled` runs after
    /// that commit lands. A newer call restarts the quiet interval. It commits through
    /// `commitSeek`, not a bare `seek`, so the seek hold and the transport reconcile apply.
    public func scheduleSeek(to seconds: Double, settled: (@MainActor () async -> Void)? = nil) {
        seekCommits.schedule(seconds) { [self] target in
            await commitSeek(to: CMTime(seconds: target, preferredTimescale: 600))
            await settled?()
        }
    }

    /// Commits the pending burst now (the user left the surface early). No-op with none pending.
    public func flushPendingSeek() {
        seekCommits.flush { target in
            Task { await commitSeek(to: CMTime(seconds: target, preferredTimescale: 600)) }
        }
    }

    /// Drops the pending burst without committing, because another seek path takes over. Exit
    /// does this itself.
    public func cancelPendingSeek() { seekCommits.cancel() }

    /// Bails the start path when the player is exiting (`beginExit()`/`stop()`) or
    /// the hosting `.task` was cancelled (the view disappeared mid-load). Checked
    /// after every await between "play tapped" and "engine playing" so a slow
    /// resolve can never start audio after the player is gone.
    private func checkStillActive() throws {
        if isExiting { throw CancellationError() }
        try Task.checkCancellation()
    }

    /// The same fence for work that belongs to ONE session: a load parked across a
    /// `resetForReplay` (retry, auto-advance) finds the exit fence disarmed again, so
    /// `isExiting` alone would let it wake up and play the previous item into the session
    /// that replaced it. Aborting exactly like an exit is what the callers already handle.
    private func checkStillActive(generation: Int) throws {
        try checkStillActive()
        if generation != sessionGeneration { throw CancellationError() }
    }

    /// Ends the player for good, as the host does once the player's task ends however it
    /// closed: the exit hand-off first (a host that went away without a dismissal still cuts
    /// audio and holds the frame), then the teardown, then whatever replay it cut short.
    /// `releasingDevice` runs before the teardown's network reports, once nothing of this player
    /// can reach the audio session again: the replay it cut short has returned, since a failed
    /// start ends its audio only after its own network call; the teardown has drained the engines
    /// and deactivated audio; and no call is in flight.
    func close(releasingDevice: @escaping @MainActor () -> Void) async {
        beginExit()
        let replay = replaying
        replay?.cancel()
        let released = Task {
            await replay?.value
            let settled = Observations { self.teardownReleasedAudio && self.audioSession.isIdle }
            for await isSettled in settled where isSettled {
                break
            }
            releasingDevice()
        }
        await stop()
        await replay?.value
        await released.value
        announcementListeners.values.forEach { $0.finish() }
    }

    /// What VoiceOver should hear, each as it falls due, until the player closes.
    public func announcements() -> AsyncStream<String> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<String>.makeStream()
        announcementListeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor [weak self] in self?.announcementListeners[id] = nil }
        }
        return stream
    }

    private func announce(_ words: String) {
        announcementListeners.values.forEach { $0.yield(words) }
    }

    /// Tears the session down, once. A second call joins the teardown in flight instead of
    /// returning before it is done. The teardown runs outside the caller's cancellation: the
    /// host calls this from a cancelled task, and nothing here may be cut short.
    public func stop() async {
        let teardown = stopping ?? Task { await self.tearDownSession() }
        stopping = teardown
        await teardown.value
    }

    private func tearDownSession() async {
        cancelTranscodeWarmup()
        seekCommits.cancel()
        // Final local-resume write for SMB sessions — no throttle, and BEFORE teardown
        // zeroes currentPosition. The store's own rules turn a <5s or ≥95%-of-known-
        // duration position into a clear. Skipped at exactly zero: a session that never
        // produced a beat (failed load, exit during resolve) must not wipe the stored
        // resume it was about to honor — the Jellyfin analog of reportStoppedIfNeeded's
        // open-session gate. Nil after: the session is over.
        if let session = fileSession {
            // Captured before clearing: the terminal write below needs the key.
            let resumeKey = session.resumeKey
            // Clears the session (id + throttle clock) and awaits a stale throttled
            // save so it can't outrun this terminal write.
            await clearSMBSession()
            if CMTimeGetSeconds(currentPosition) > 0 {
                await fileResumeStore.save(
                    position: currentPosition,
                    duration: hasKnownDuration ? currentDuration : nil,
                    for: resumeKey
                )
            }
        }
        transportTask?.cancel()
        transportTask = nil
        nowPlaying.clear()
        // Drains every engine teardown this session started, including one a track switch
        // left running, so nothing that re-reads `engine` can poke one that is winding down.
        await tearDownEngine()
        // Before anything that waits on the network: the presenter holds the next pick until
        // here, and that pick activates the same audio session.
        await audioSession.deactivate()
        teardownReleasedAudio = true
        scrubPreviews.reset()
        await tearDownSMBBridge()
        await reporter.stopEncodingIfNeeded()
        await reporter.reportStoppedIfNeeded(at: lastPosition)
        playingItem = nil
        accent.reset()
        pendingItemID = nil
        pendingFromBeginning = false
        fileResolve = nil
        currentAudioStreamIndex = nil
        currentSubtitleStreamIndex = nil
        // A reload in flight is abandoned by reloadTranscode's exit fence; clear the intent
        // too so a retry()/replay can't inherit a stale target, pick or latch. The
        // generation bump is what stops the DRAIN — and the reload parked inside it — from
        // waking up in the session that replaced this one: `isExiting` can't, because
        // `resetForReplay` disarms it again for the fresh start.
        sessionGeneration &+= 1
        pendingReload = PendingReload()
        reloadInFlight = nil
        if case .loading(.reload) = surface { surface = .loading(.cold) }
        // The held frame is deliberately NOT released here: `stop()` always runs with the
        // exit fence armed, and the exit freeze is what the card slides out on. The one
        // caller that comes back (`resetForReplay`) releases it itself, after disarming
        // the fence.
        availableAudioTracks = []
        availableSubtitleTracks = []
        subtitleRowIDsByStream = [:]
        selectedAudioTrack = nil
        selectedSubtitleTrack = nil
        trackSwitchFailure = nil
        subtitleDisplay.endSession()
        subtitleURLs = [:]
        fileSubtitles = [:]
        landedSubtitle = nil
        pendingSubtitlePick = nil
        subtitleFileTracks = []
        currentPosition = .zero
        lastPosition = .zero
        // The session is over, so any outstanding scrub target is too — a `retry()`/
        // `resetForReplay` restart must publish the NEW stream's beats, not a dead
        // seek's destination. (Deliberately NOT cleared in a transcode reload: that
        // window is exactly what the hold exists to cover.)
        flight = nil
        isHoldingStillFrame = false
        currentDuration = .zero
        chapterFractions = []
        bufferedTo = nil
        succession.reset()
        stall.clear()
        isPlaying = false
        desiredPlaying = false
        // NOTE: playbackRate is deliberately NOT reset here. retry() routes through
        // stop()→start(); zeroing it would silently drop the user's chosen speed on
        // the fresh engine (beginPlayback's re-apply guard would see 1.0×). A real
        // dismiss discards the whole view model, so the next item starts at the
        // init default (1.0×) anyway.
    }

    public func retry() async {
        let item = playingItem
        let id = pendingItemID
        let smb = fileResolve
        // Captured before resetForReplay() clears it (same pattern as item/id above) —
        // a retry after a failed restart must stay a restart, not quietly resume.
        let fromBeginning = pendingFromBeginning
        await replay(origin: .retry) {
            if let smb { await self.start(resolvingFile: smb) }
            else if let item { await self.start(item: item, fromBeginning: fromBeginning) }
            else if let id { await self.start(itemID: id, fromBeginning: fromBeginning) }
            else { Log.playback.error("retry() had no item or id to replay") }
        }
    }

    /// Tears the session down and starts a fresh one on this view model, as one task `close()`
    /// can cancel and join, so no replay outlives the player. A replay already in flight wins.
    private func replay(origin: OpenOrigin, _ start: @escaping () async -> Void) async {
        guard replaying == nil else { return }
        let task = Task {
            guard await resetForReplay() else { return }
            diagnostics.armOpen(origin: origin)
            await start()
        }
        replaying = task
        await task.value
        replaying = nil
    }

    /// Tears the current session down (reporting its stop, killing its encode job)
    /// and clears the per-session fences so a fresh `start` can run on this same
    /// view model. Shared by `retry()` (same item) and `replacePlayback` (episode
    /// swap). `stop()` arms the exit fence; this is a restart, not an exit, so the
    /// fence is disarmed for the fresh start path — unless the player closed meanwhile,
    /// which returns false and leaves it armed.
    private func resetForReplay() async -> Bool {
        await stop()
        guard !isClosed else { return false }
        stopping = nil
        teardownReleasedAudio = false
        // Release any held frame THROUGH the action, not by clearing the flag alone: on
        // an in-place retry the host UIView survives, and a flag-only reset would strand
        // the pinned snapshot over the replayed video (the beat-side unfreeze guards on
        // the flag and would no-op forever). If the host is already gone the action's
        // weak view makes this a no-op. AFTER the fence is disarmed, since the fence is
        // what keeps `stop()` from doing this on a real exit.
        unfreezeVideoSurface()
        diagnostics.cancelOpen()
        surface = .idle
        return true
    }

    public func selectAudioTrack(_ track: AudioTrack) async {
        // The engine has no decoder for this track's codec — picking it would play
        // silence. The menu already shows it as unavailable; this is the choke point
        // every other caller (remote commands, the playback lab) goes through, so the
        // rule lives here too. Nothing to record: the user's real selection is unchanged.
        guard !track.isUnsupported else { return }
        // A cold start is the one window a pick still can't survive: there is no session,
        // no track list and no `pendingReload` road to merge into yet. A pick made during a
        // RELOAD is queued below and honored by that reload's successor.
        guard !isStartingPlayback else { return }
        // Re-picking the playing track is a no-op: on transcode it would be a
        // full re-resolve + reload hitch, on direct-play a pointless preference
        // round-trip. (A failed switch restores `selectedAudioTrack` to the
        // fallback first, so the scrim's retry still passes this guard.)
        guard track != selectedAudioTrack else { return }
        // While a reload runs, `resolved` is answering for a session that is being replaced:
        // the server is allowed to come back with a direct-play stream, and it lands in
        // `resolved` while `loadAndPlay` is still mid-swap — so the `method` read below would
        // re-point an engine that is being torn down. Queue instead, exactly as `seek(to:)`
        // and `selectSubtitleTrack` do, and let the reload's successor bring the pick up.
        if isReloadingTranscode {
            await queueAudioReload(to: track)
            return
        }
        // Direct-play has every track in the stream → switch in-engine (instant).
        // Transcode carries only the baked-in rendition → re-resolve around the
        // chosen source index (track.id) and reload at the current position.
        if resolved?.method == .transcode {
            // Transcode menus carry `.jellyfinStream` ids — the source stream index
            // the server selects by. A non-jellyfin id here would be a wiring bug.
            guard track.id.jellyfinStreamIndex != nil else { return }
            await queueAudioReload(to: track)
        } else {
            guard let engine else { return }
            await engine.setAudioTrack(track)
            selectedAudioTrack = track
            persistTrackSelection(.audio(languageCode: track.languageCode))
        }
    }

    /// Optimistically adopt an audio target and hand it to the reload queue — the mirror of
    /// `queueSubtitleReload`, and the one road every transcode audio pick takes.
    private func queueAudioReload(to track: AudioTrack) async {
        // Changing your mind BACK to the track that is still playing: cancel the dimension
        // instead of spending a reload arriving where the stream already is. (`previous` is
        // the pre-pick selection, so this is exactly "the queued change is now a no-op".)
        if pendingReload.audio?.previous == track {
            pendingReload.audio = nil
            selectedAudioTrack = track
            return
        }
        pendingReload.merge(audio: track, previous: selectedAudioTrack)
        selectedAudioTrack = track
        trackSwitchFailure = nil
        await drainPendingReloads()
    }

    /// Show the loading affordance for a pick that is about to be made.
    ///
    /// **Synchronous, and separate from `selectSubtitleTrack` on purpose.** The menu
    /// dismisses on the tap's own turn, and every path from the tap to the fetch suspends
    /// first (`engine.setSubtitleTrack(nil)` at minimum), so a state written inside the
    /// async pick lands after the panel showing it is gone. The view calls this before it
    /// closes the menu; the fetch itself re-asserts the same slot once it starts
    /// (`SubtitleDisplay.show`), which is all a programmatic pick needs. Idempotent.
    ///
    /// Nothing to show for Off, for a burn-in (a re-resolve, with its own scrim), or for
    /// a track already in the session cache — that pick is instant.
    public func armSubtitleFetchIndicator(for track: SubtitleTrack?) {
        guard let document = subtitleDocument(for: track) else { return }
        subtitleDisplay.armFetchIndicator(for: document)
    }

    public func selectSubtitleTrack(_ track: SubtitleTrack?) async {
        // Whatever this pick fetches holds the indicator itself from here, so the view's arm
        // ends with the pick on every road, including the ones that fetch nothing.
        let armed = subtitleDocument(for: track)
        defer {
            if let armed { subtitleDisplay.disarmFetchIndicator(for: armed) }
        }
        // Same cold-start-only rule as `selectAudioTrack`. Mid-reload picks are queued
        // instead: `resolved` still points at the outgoing session, so every branch that
        // would otherwise act NOW — a sidecar fetch, a bare Off — has to wait for the
        // session the reload is bringing up, which is what `pendingReload` buys.
        guard !isStartingPlayback else { return }
        // Re-picking the row already checked is a no-op on every road below — a re-resolve
        // and reload for a stream already playing, or a re-fetch of the overlay already up.
        // Above the mid-reload road, not inside it: a re-tap during a reload used to spend a
        // whole extra reload arriving where the pick already was. (A failed switch restores
        // `selectedSubtitleTrack` to the fallback first, so the scrim's retry still passes.)
        // Off is the one pick whose checkmark can lie: a transcode resolved with NO subtitle
        // index shows Off checked while the server was left to choose, so an explicit Off
        // there is real intent — it pins the `-1` sentinel the next reload must carry.
        let offIsUnpinned = track == nil && resolved?.method == .transcode && currentSubtitleStreamIndex != -1
        guard track != selectedSubtitleTrack || offIsUnpinned else { return }
        // While a reload runs, EVERY branch below is answering about the outgoing session —
        // its `subtitleURLs`, its burned-in image, its clock. One road out: queue, and let
        // the reload's successor bring the pick up against the session it opens.
        if isReloadingTranscode {
            await queueSubtitleReload(to: track)
            return
        }
        // A burned-in (image) subtitle has no sidecar to fetch — the server can only
        // deliver it baked into the video, which costs a full re-encode. Route through
        // the same re-resolve `selectAudioTrack` uses instead of the sidecar-fetch
        // path below; the picked index lands as `subtitleStreamIndex` on the next
        // PlaybackInfo POST and the server burns it in from there.
        if let track, track.isBurnedIn {
            guard track.id.jellyfinStreamIndex != nil else { return }
            await queueSubtitleReload(to: track)
            return
        }
        // Leaving an ACTIVE burn-in for anything else — Off or a text sub — needs the
        // same re-resolve a pick INTO a burn-in gets above: the server is still
        // re-encoding the old image into the video until a fresh transcode says
        // otherwise. Without this, "Off" doesn't turn it off, and a text pick just
        // draws its overlay on top of the still-burned-in image (double-stacked).
        // Picking one burn-in into another already reloads unconditionally above, so
        // this only matters for the two branches below.
        let leavingBurnIn = resolved?.method == .transcode && selectedSubtitleTrack?.isBurnedIn == true
        // A `.jellyfinStream` id is an external/sidecar text sub we render ourselves
        // (transcode: every text sub; direct-play: the external ones) — fetch + draw it
        // via SubtitleOverlayView with the engine's own subtitle held off. An embedded
        // direct-play track carries an `.avKitOption` id the engine renders; `nil`
        // is Off.
        if let track, let stored = track.id.fileStreamIndex.flatMap({ fileSubtitles[$0] }) {
            // The engine's own subtitle goes off first, as for any subtitle the app draws.
            let generation = sessionGeneration
            await engine?.setSubtitleTrack(nil)
            guard generation == sessionGeneration else { return }
            selectedSubtitleTrack = track
            pendingSubtitlePick = SubtitlePick(track: track)
            subtitleBeforeFileSubtitle = landedSubtitle
            subtitleDisplay.show(stored.lines, languageCode: track.languageCode)
            subtitleLanded(track)
        } else if let track, let index = track.id.jellyfinStreamIndex {
            // Leaving an active burn-in forces the reload-then-activate path, and must wait
            // for the fresh item before fetching: the outgoing session is still burning the
            // image in, and its subtitleURLs are stale.
            if leavingBurnIn {
                await queueSubtitleReload(to: track)
                return
            }
            pendingSubtitlePick = SubtitlePick(track: track)
            await activateSidecarSubtitle(track, index: index)
        } else if resolved?.method == .transcode {
            if leavingBurnIn {
                await queueSubtitleReload(to: nil)
                return
            }
            // Transcode Off, no active burn-in: no engine subtitle exists (subs never
            // ride the manifest) and the server isn't burning anything in, so just drop
            // the overlay and record Jellyfin's "no subtitle" sentinel — no reload earned.
            selectedSubtitleTrack = nil
            currentSubtitleStreamIndex = -1
            subtitleDisplay.clear()
            pendingSubtitlePick = SubtitlePick(track: nil)
            subtitleLanded(nil)
        } else {
            // Direct-play EMBEDDED track (or Off): the engine renders it. Clear any
            // client-side sidecar that a prior external selection left up.
            guard let engine else { return }
            await engine.setSubtitleTrack(track)
            subtitleDisplay.clear()
            selectedSubtitleTrack = track
            pendingSubtitlePick = SubtitlePick(track: track)
            subtitleLanded(track)
        }
    }

    /// Optimistically adopt a subtitle target and hand it to the reload queue — the one
    /// road for every subtitle pick that costs a re-resolve (into a burn-in, out of one,
    /// or made while a reload is already running). The verification,
    /// the sidecar activation and the rollback all live in `settle`, so this is only the
    /// optimistic half.
    private func queueSubtitleReload(to target: SubtitleTrack?) async {
        // Changing your mind BACK, as in `queueAudioReload` — plus the overlay the queued
        // pick optimistically dropped, since the previous session is still the mounted one.
        if let queued = pendingReload.subtitle, queued.previous == target {
            pendingReload.subtitle = nil
            selectedSubtitleTrack = target
            restoreSidecarSubtitle(target)
            return
        }
        pendingReload.merge(subtitle: target, previous: selectedSubtitleTrack)
        selectedSubtitleTrack = target
        trackSwitchFailure = nil
        // No overlay renders while the reload is in flight — drop whatever sidecar was
        // showing (a burn-in target shows nothing either way; `settle`'s not-landed arms
        // re-arm it via `restoreSidecarSubtitle` if the previous track had one).
        subtitleDisplay.clear()
        await drainPendingReloads()
    }

    /// Activate a client-rendered sidecar subtitle: the app draws it via
    /// `SubtitleOverlayView`, so the ENGINE must not also render one. Deselecting the
    /// engine subtitle is mandatory on EVERY external pick: AVFoundation auto-selects an
    /// embedded default through its media selection criteria, so a stray embedded sub
    /// would otherwise render THROUGH the overlay. Harmless no-op on the transcode path,
    /// which has no in-manifest text track to deselect.
    private func activateSidecarSubtitle(_ track: SubtitleTrack, index: Int) async {
        // The deselect is the one await between the pick and every write below it, and the
        // drain's generation fences sit OUTSIDE `settle` — so a session handoff landing here
        // wrote the previous item's index, checkmark and sidecar fetch into the session that
        // replaced it. Every caller is covered, cold start included, at no call-site cost.
        let generation = sessionGeneration
        await engine?.setSubtitleTrack(nil)
        guard generation == sessionGeneration else { return }
        // Drop the OUTGOING track's cues before the fetch. The menu already reads
        // the new language, and a cold embedded stream can take seconds to extract
        // server-side — leaving the old bitmaps up for that window shows one
        // language while the UI claims another.
        subtitleDisplay.clear()
        currentSubtitleStreamIndex = index
        selectedSubtitleTrack = track
        showSubtitleDocument(of: track)
    }

    /// Draws the document `track` names, or nothing when the session has none for it.
    private func showSubtitleDocument(of track: SubtitleTrack) {
        if let document = subtitleDocument(for: track) {
            subtitleDisplay.show(document)
        } else {
            subtitleDisplay.clear()
        }
    }

    /// Re-arms the client overlay for the track a failed/abandoned subtitle switch fell
    /// back to — every `settle` failure/abandon arm (a pick INTO a
    /// burn-in, or leaving one for Off/a text sub) clears the sidecar optimistically
    /// before the re-resolve; when that re-resolve doesn't land, the still-mounted
    /// previous session needs its text overlay back (a bare Off/burn-in track needs
    /// nothing — there's no sidecar to fetch either way).
    private func restoreSidecarSubtitle(_ track: SubtitleTrack?) {
        guard let track, track.id.jellyfinStreamIndex != nil, !track.isBurnedIn else { return }
        showSubtitleDocument(of: track)
    }

    /// Jellyfin's word for burn-in in the per-stream delivery method it reports back
    /// on every resolve. Compared case-insensitively — it's a wire enum name, not a
    /// value we control.
    private static let burnInDeliveryMethod = "encode"

    /// Whether the CURRENTLY resolved session says it is painting the subtitle at
    /// `index` into the video. This is the only client-visible proof a burn-in pick
    /// took: the server answers a request it won't honor with a perfectly normal
    /// stream that simply has no subtitle in it. Shared by the post-switch check and
    /// the debug panel, so both read the same verdict.
    public func serverBurnsInSubtitle(at index: Int) -> Bool {
        guard let stream = resolved?.mediaStreams.first(where: {
            $0.kind == .subtitle && $0.index == index
        }) else { return false }
        return stream.subtitleDeliveryMethod?.lowercased() == Self.burnInDeliveryMethod
    }

    /// Fire-and-forget preference write-back: the service gates on the user's
    /// Remember-Selections flags and swallows failures, so this can ride every
    /// successful pick without touching playback.
    private func persistTrackSelection(_ update: TrackSelectionUpdate) {
        guard let info = server?.info else { return }
        Task { await info.rememberTrackSelection(update) }
    }

    /// The server's negotiation for `id`. The selection is nil on first play (the server's
    /// default) and carries the user's picks when a track is switched on a transcode.
    private nonisolated static func resolve(
        _ id: ItemID, on server: JellyfinPlayback?, _ caps: DeviceCapabilities, _ startTime: CMTime?, _ selection: StreamSelection?
    ) async throws -> ResolvedPlayback {
        guard let server else { throw AppError.playback(.unsupportedFormat(reason: nil)) }
        return try await server.info.resolve(item: id, capabilities: caps, startTime: startTime, selection: selection)
    }

    // MARK: - Server language preferences (initial tracks)

    /// Jellyfin folds the user's language preferences (audio/subtitle language,
    /// subtitle mode, PlayDefaultAudioTrack) into PlaybackInfo's default stream
    /// indices — the server is the single implementation of that logic. On the
    /// transcode path the audio default is baked into the stream; the subtitle
    /// default is surfaced here as the initial sidecar selection. Text subs only:
    /// burn-in is opt-in, so a PGS/VobSub default (however the server picked it)
    /// is never auto-applied — that would silently force a re-encode (and
    /// possibly HDR→SDR) on first play with no user action. The user can still
    /// pick it explicitly from the menu.
    private func applyTranscodeDefaultSubtitle(from resolved: ResolvedPlayback) async {
        guard let index = resolved.defaultSubtitleStreamIndex,
              let track = availableSubtitleTracks.first(where: { $0.id == .jellyfinStream(index) && !$0.isBurnedIn })
        else { return }
        await activateSidecarSubtitle(track, index: index)
    }

    /// Direct-play analog of `applyTranscodeDefaultSubtitle`: the whole file is
    /// delivered, so the ENGINE picks initial tracks by its own rules (AVKit:
    /// system language + accessibility) and the server's preference-derived
    /// defaults never apply on their own. Re-point the engine when the user's
    /// Jellyfin preference disagrees; when no track matches the preferred
    /// language, leave the engine's pick — the graceful fallback.
    private func applyServerPreferredTracks() async {
        guard let resolved, let engine else { return }

        // AUDIO — match the default stream's language against the inventory.
        if let index = resolved.defaultAudioStreamIndex,
           let preferred = resolved.mediaStreams.first(where: { $0.kind == .audio && $0.index == index }),
           let language = preferred.language,
           !TrackLanguage.matches(selectedAudioTrack?.languageCode, language),
           // A track the engine can't decode is not a candidate — auto-selecting the
           // user's preferred language would trade the engine's working pick for silence.
           let match = availableAudioTracks.first(where: {
               !$0.isUnsupported && TrackLanguage.matches($0.languageCode, language)
           }) {
            await engine.setAudioTrack(match)
            selectedAudioTrack = match
        }

        // SUBTITLES — only when the server's mode+language logic says one should show.
        //
        // The preference is a STREAM index; the menu is keyed by RENDERER. Go through
        // the join the menu recorded (`subtitleRowIDsByStream`) rather than assuming
        // `.jellyfinStream(index)`: a PGS/VobSub stream the engine can draw carries the
        // ENGINE's id, and matching on the stream id alone silently dropped every such
        // default on the floor.
        guard let index = resolved.defaultSubtitleStreamIndex,
              let rowID = subtitleRowIDsByStream[index],
              let row = availableSubtitleTracks.first(where: { $0.id == rowID })
        else { return }
        // `!isBurnedIn` mirrors the transcode default: burn-in is opt-in, so a default
        // that can only be delivered by re-encoding the video never fires on its own.
        // An image sub the engine renders locally is NOT that — it costs nothing, so it
        // is honoured like any other.
        guard !row.isBurnedIn else { return }
        if let sidecarIndex = row.id.jellyfinStreamIndex {
            // A sidecar default is an EXPLICIT server preference, so it overrides the
            // engine's own auto-pick. The engine selects a default/forced embedded sub on its own, and the
            // `.ready` inventory seed above adopts it into `selectedSubtitleTrack`; gating this
            // branch on `selectedSubtitleTrack == nil` (as it used to) let that embedded pick win
            // the race and strand the external default while the embedded one rendered THROUGH the
            // overlay (the double-subtitle bug). `activateSidecarSubtitle` holds the engine subtitle
            // off (`setSubtitleTrack(nil)`) so only the client-drawn sidecar shows.
            await activateSidecarSubtitle(row, index: sidecarIndex)
        } else {
            await activateEngineSubtitle(row)
        }
    }

    /// The engine-rendered counterpart of `activateSidecarSubtitle`: the row's id IS the
    /// engine's track, so the pick is a plain `setSubtitleTrack`. Any client-drawn sidecar
    /// a prior selection left up has to go — two renderers would otherwise stack.
    ///
    /// Not routed through `selectSubtitleTrack`, for the same reason the sidecar path
    /// isn't: this runs from the `.ready` beat, inside the `isStartingPlayback` window
    /// that method deliberately drops user picks in.
    private func activateEngineSubtitle(_ track: SubtitleTrack) async {
        guard let engine else { return }
        await engine.setSubtitleTrack(track)
        subtitleDisplay.clear()
        selectedSubtitleTrack = track
        subtitleLanded(track)
    }

    /// The user's subtitle style, pushed by the overlay whenever preferences or the render
    /// geometry change. Converted SRT/VTT takes it; authored ASS/SSA keeps its own.
    public func applySubtitleAppearance(converted: SubtitleStyleOverride?) {
        subtitleDisplay.applyAppearance(converted: converted)
    }

    /// Native video dimensions for the renderer's storage size — what authored `\pos`
    /// coordinates and border/shadow scale are computed against. Nil (SMB, or a
    /// server that omitted dimensions) falls back to the render canvas, which is
    /// correct-aspect anyway.
    public var videoStorageSize: CGSize? {
        guard let stream = resolved?.mediaStreams.first(where: { $0.kind == .video }),
              let width = stream.width, let height = stream.height,
              width > 0, height > 0
        else { return nil }
        return CGSize(width: width, height: height)
    }

    /// How an engine-reusing reload ended — drives `settle`'s selection restores and the
    /// failure scrim.
    private enum TrackSwitchOutcome {
        case completed
        /// The reload was dropped or cancelled (re-entrant pick / player exit) —
        /// nothing changed; restore the menu selection quietly.
        case abandoned
        /// The re-resolve failed while the outgoing stream was still mounted:
        /// playback resumed on the previous track (the silent fallback).
        case fellBack(AppError)
        /// The engine was lost mid-reload — phase is `.failed`, the general error
        /// scrim owns the surface.
        case failed
    }

    /// The one seek entry point for every source: scrub, chapter jump, segment skip,
    /// and the Now Playing remote. Every seek goes in-stream, transcodes included: an
    /// out-of-buffer transcode seek makes Jellyfin restart ffmpeg at the target segment
    /// under the item's established timeline mapping. Jellyfin 12 restarts a video
    /// re-encode frame-accurately (accurate_seek, with copied audio trimmed to the target),
    /// so the sidecar cue overlay stays in sync. A VIDEO-COPY remux still starts at a
    /// keyframe (+0.5s seek pad, long-GOP gaps), which shifted the mapping under the
    /// sidecar cues on device on 2026-07-17 (b1adcaa4); if that recurs on Jellyfin 12,
    /// a remux needs its out-of-buffer seeks rebuilt as a fresh session again.
    ///
    /// Returns `true` when the seek was handed to the reload in flight, `false` when it went
    /// to the engine now.
    @discardableResult
    func seek(to target: CMTime) async -> Bool {
        // Exit fence: the engine is stopped and its audio is ended for good the moment the
        // player starts leaving, but the surfaces above are still mounted for the whole
        // slide-out and a seek arriving now would re-buffer a dead session.
        guard !isExiting else { return false }
        guard let engine else { return false }
        // A reload in flight takes the newest target: seeking the engine now would hit it
        // mid-`load()`. The drain resumes a queued pick's reload there, or seeks the engine
        // there in-stream once the last reload has landed.
        if isReloadingTranscode {
            pendingReload.merge(position: target)
            return true
        }
        seekInEngine = target
        await engine.seek(to: target)
        return false
    }

    /// A gesture has taken the bar: the finger (or the tvOS swipe) is previewing `requested`
    /// while the picture stays where it is. Nothing is dispatched — this is the state the
    /// concrete/virtual split draws, and the state a commit converts.
    ///
    /// Idempotent: a second begin inside a live preview is an update, so no re-entry into the
    /// gesture can re-anchor the origin the user has been watching.
    public func beginPreview(at requested: CMTime, continuous: Bool = false) {
        if flight?.stage == .previewing {
            updatePreview(to: requested)
        } else {
            flight = SeekFlight(id: nextFlightID(), played: concretePosition,
                                requested: requested, progress: .previewing(over: seekHold))
        }
        isPreviewBubbleActive = continuous && hasKnownDuration
        if continuous, hasKnownDuration {
            let duration = CMTimeGetSeconds(currentDuration)
            let seconds = CMTimeGetSeconds(requested)
            let clamped = seconds.isFinite ? min(max(seconds, 0), duration) : 0
            let played = CMTimeGetSeconds(concretePosition)
            let clampedPlayed = played.isFinite ? min(max(played, 0), duration) : 0
            scrubPreviews.update(
                to: .seconds(clamped),
                playbackPosition: .seconds(clampedPlayed),
                targetPixelHeight: previewTargetPixelHeight
            )
        } else {
            scrubPreviews.end()
        }
    }

    /// The preview moved. Same flight, same origin, same identity — only the promise changes.
    func updatePreview(to requested: CMTime) {
        guard let live = flight, live.stage == .previewing else { return }
        flight = SeekFlight(id: live.id, played: live.played,
                            requested: requested, progress: live.progress)
    }

    /// Clears the floating scrub preview thumbnail and cancels any in-flight preview fetch or
    /// decode without disturbing the scrubber's seek flight. Called synchronously when a
    /// continuous drag or swipe commits, before the async `commitSeek` task runs.
    public func endScrubPreview() {
        isPreviewBubbleActive = false
        scrubPreviews.end()
    }

    /// The gesture ended without committing — an explicit cancel (tvOS Back out of a swipe
    /// scrub), or a drag released on a player that can't seek. The bar goes back to whatever it
    /// was showing BEFORE the gesture: a still-unlanded commit if one stands (the preview
    /// superseded it, and cancelling hands it back — with the preview's own id, so nothing that
    /// is already drawn restarts), or nothing at all.
    public func cancelPreview() {
        isPreviewBubbleActive = false
        scrubPreviews.end()
        guard let live = flight, live.stage == .previewing else { return }
        flight = live.hold.map {
            SeekFlight(id: live.id, played: live.played, requested: $0.target, progress: .committed)
        }
    }

    private func nextFlightID() -> UInt64 {
        lastFlightID += 1
        return lastFlightID
    }

    /// THE seek every surface commits through — both scrubs, the chapter list, the Now Playing
    /// remote, the tvOS reducer's `.seek` effect, VoiceOver. It is three things at once: the
    /// flight's `.previewing` → `.committed` transition, `seek(to:)`, and the reconciliation
    /// that leaves the engine's transport where the user's intent says.
    ///
    /// That last part reads `desiredPlaying` HERE, at the point of use, and takes no `resume`
    /// parameter — a snapshot taken when the gesture started carries no information the live
    /// value doesn't, only staleness. The window is long: a seek merged into a track-switch
    /// reload waits out `reloadTranscode`, and any seek can sit for seconds behind the
    /// engine's own fetch. Anything that moves the intent inside it — a Select on the tvOS floor, a
    /// lock-screen or headphone press, a terminal beat, a failed track switch falling back —
    /// owns the transport, and a replayed snapshot would command the engine behind its back
    /// with nothing to self-heal it, because every transport surface draws from intent.
    ///
    /// Intent, never the `isPlaying` mirror: the mirror can read paused simply because a scrub
    /// or a seek fetch is in flight, and resuming off that stale read is the stuck-paused bug.
    public func commitSeek(to target: CMTime) async {
        // Exit fence, and the load-bearing one: every scrub surface COALESCES its commit
        // (`SeekCommitCoalescer`, ~400ms), so a drag released just before the close button
        // lands here inside the dismiss animation, and a resume would call `engine.play()`,
        // unmuting and restarting the audio the exit just ended. The engine's own latch
        // refuses that play; this refuses to issue it at all.
        guard !isExiting else { return }
        scrubPreviews.end()
        let target = outsideEmptyStretches(target)
        // Publish the destination BEFORE the seek. A commit merged into a reload waits behind
        // `performTranscodeReload`, which raises the `.loading` scrim and drops every engine
        // beat for its whole duration, and an in-stream seek re-buffers on stale beats — so
        // without this the bar would keep reading the pre-scrub clock and snap back to A.
        // The hold keeps it there — moving only with the engine's own `.projected` beats —
        // until an `.observed` one lands: the seek-settle contract's "this is my clock, with
        // no seek of mine outstanding" (`PositionProvenance`).
        // The `.previewing` → `.committed` transition, and the ONE place the chaining rule
        // lives: the new flight's A is `concretePosition` rather than `currentPosition`, so a
        // commit made while an earlier one is still unlanded inherits the position the picture
        // never left. Reading the displayed position here would span from a target nothing ever
        // played, and the crossing would launch from a dot that has been sitting at the real A
        // all along. A fresh id supersedes whatever was in flight: the bar drops the old span on
        // an integer compare, with no tolerance to get wrong.
        let committed = nextFlightID()
        flight = SeekFlight(id: committed, played: concretePosition,
                            requested: target, progress: .committed)
        armSeekHoldWatchdog()
        stall.arm()
        lastPosition = target
        currentPosition = target
        // Now Playing extrapolates its clock from the last write, and a commit merged into a
        // reload drops every engine beat for seconds — so without this the lock screen counts
        // on from the PRE-scrub position while the in-app bar sits on the target.
        showOnLockScreen(position: target, duration: currentDuration, playing: desiredPlaying)
        let holdOwner = scrubHoldOwner
        let mergedIntoReload = await seek(to: target)
        // The engine's seek returned inside the debounce, so there was no wait to show. A
        // playing engine publishes nothing as it lands: its next beat is a tick up to half a
        // second away, and waiting for that one would raise the scrim over a moving picture.
        if !mergedIntoReload, flight?.id == committed { stall.cancelPending() }
        // The head of the trail. Everything downstream (the session transition, that session's
        // first live beat) is only readable against the commit that asked for it: where the
        // user went, whether it waits on a reload, and what transport it owes them back.
        Log.playback.info(
            """
            scrub commit: target=\(CMTimeGetSeconds(target), format: .fixed(precision: 1), privacy: .public)s \
            merged=\(mergedIntoReload, privacy: .public) intent=\(self.desiredPlaying ? "play" : "pause", privacy: .public)
            """
        )
        // Re-check: `beginExit()` is synchronous MainActor work and can land while this
        // commit is suspended inside the seek above, whose fenced return (`false`) is
        // indistinguishable from an ordinary in-stream seek.
        guard !isExiting else { return }
        // A drag that began while this seek waited owns the hold now, and its own end (a commit
        // or `endScrubHold`) reconciles the transport. Ending the hold here resumed playback
        // under its finger.
        guard scrubHoldOwner == holdOwner else { return }
        // The commit is what the hold was holding for, so this is where it ends. The reconcile
        // runs whether or not a hold was up: it asks the question every shape of commit was
        // approximating — where should the engine be right now — and it is the one that is
        // ORDERED against the seek, which the reload's own tail (`loadAndPlay`) cannot be for
        // an in-stream seek that never reloaded. This is `endScrubHold` without its guard, so
        // the command goes out exactly once.
        isHoldingStillFrame = false
        commandTransport(engineShouldPlay)
    }

    /// `target`, or where a seek to it lands when it falls in an empty stretch: a seek into
    /// one would hold the picture before it until the stretch had played.
    private func outsideEmptyStretches(_ target: CMTime) -> CMTime {
        EmptyStretchLanding.landing(
            seekingTo: CMTimeGetSeconds(target), from: CMTimeGetSeconds(concretePosition),
            in: emptyStretches, duration: CMTimeGetSeconds(currentDuration)
        ).map { CMTime(seconds: $0, preferredTimescale: 600) } ?? target
    }

    /// Playback at `position` has run into an empty stretch, which AVPlayer plays through on
    /// the picture before it: seek to the stretch's end instead. `position` is one the engine
    /// observed: its clock still reads the stretch while the seek out of it is landing.
    private func skipEmptyStretch(at position: CMTime) {
        guard let end = EmptyStretchLanding.landing(
            seekingTo: CMTimeGetSeconds(position), from: CMTimeGetSeconds(position),
            in: emptyStretches, duration: CMTimeGetSeconds(currentDuration))
        else { return }
        // The engine's seek returns when it has landed, and its beats are how it lands.
        Task { await commitSeek(to: CMTime(seconds: end, preferredTimescale: 600)) }
    }

    /// Single-flight drain of `pendingReload`, and the ONLY caller of `reloadTranscode`:
    /// takes whatever is standing, reloads once around it, settles every dimension, then
    /// loops to pick up any pick that landed during the (multi-second) re-buffer, so a pick
    /// made mid-reload costs exactly one more re-resolve. A seek left standing with no pick
    /// beside it is an in-stream seek on the session the last reload opened.
    ///
    /// Re-entrant callers return immediately: `reloadInFlight` says a loop is already
    /// running, and it will see what they merged.
    private func drainPendingReloads() async {
        guard reloadInFlight == nil else { return }
        // Every await below can resume in a session this loop no longer belongs to (see
        // `sessionGeneration`); past that point it must write NOTHING — not a settle, not
        // the latch, not the flush.
        let generation = sessionGeneration
        while pendingReload.changesTracks {
            let intent = pendingReload
            pendingReload = PendingReload()
            reloadInFlight = intent
            let outcome = await reloadTranscode(
                intent,
                // The transcode plays a full-timeline HLS playlist the engine SEEKS to the
                // resume offset (Jellyfin ignores StartTimeTicks for the playlist start), so
                // `currentPosition` is already absolute media time — resume the new stream
                // right there. (Adding the old origin double-counted it, so resume drifted
                // further forward on every track switch.)
                resumeAt: intent.position ?? currentPosition,
                audioStreamIndex: intent.audio?.pick.id.jellyfinStreamIndex ?? currentAudioStreamIndex,
                subtitleStreamIndex: intent.subtitle.map { Self.subtitleIndex(of: $0.pick) } ?? currentSubtitleStreamIndex,
                generation: generation
            )
            guard generation == sessionGeneration else { return }
            await settle(intent, outcome)
            guard generation == sessionGeneration else { return }
            reloadInFlight = nil
            // Newest-wins keeps looping, but STOP on any non-`.completed` outcome:
            // `.abandoned` (the player is exiting) would spin against the block, and
            // `.failed`/`.fellBack` would reload into a torn-down or fallback surface.
            // Anything queued during the failed attempt goes with it — the fallback resumed
            // the OLD stream, and a stale intent against it would fight the user's next move.
            //
            // Its optimistic labels go back too, but ONLY for a dimension the failed intent
            // did not carry: `settle` has already restored those to the selection that stood
            // before the run's FIRST pick, and a queued change's `previous` is the pick that
            // was in flight — a track that never played. Restoring it over the older one left
            // the menu there while the scrim named something else, and the re-tap then died
            // on `track != selectedAudioTrack`.
            guard case .completed = outcome else {
                restoreSelections(audio: intent.audio == nil ? pendingReload.audio : nil,
                                  subtitle: intent.subtitle == nil ? pendingReload.subtitle : nil)
                pendingReload = PendingReload()
                break
            }
        }
        if let target = pendingReload.position {
            pendingReload = PendingReload()
            if let engine {
                seekInEngine = target
                await engine.seek(to: target)
            }
            guard generation == sessionGeneration else { return }
        }
        // The flush the mid-reload transport guard promises. `reloadInFlight` stays set
        // through `settle` — an engine deselect plus a sidecar fetch, seconds on a text sub —
        // and a pause pressed in that window is dropped by `commandTransport` with nothing to
        // replay it: only `commitSeek` re-derives afterwards, so an audio/subtitle drain left
        // audio playing under a paused glyph.
        commandTransport(engineShouldPlay)
    }

    /// Jellyfin's "no subtitle" sentinel for an Off pick — the wire value `-1`, distinct
    /// from the `nil` that asks the server to choose again.
    private static func subtitleIndex(of track: SubtitleTrack?) -> Int {
        track?.id.jellyfinStreamIndex ?? -1
    }

    /// The ONE place a reload's outcome is answered, per dimension. Everything the old
    /// `selectAudioTrack` switch and `reloadSubtitleTranscode` switch did lives here, which
    /// is what lets a merged reload settle an audio pick and a subtitle pick from one result.
    private func settle(_ intent: PendingReload, _ outcome: TrackSwitchOutcome) async {
        switch outcome {
        case .completed:
            // Another reload is already queued, so this session is an intermediate one: its
            // sidecar URLs, its clock and its menus are all about to be replaced. Settling
            // here installs an overlay a queued Off would never clear, and a fetch between
            // iterations lets the intermediate session's observed beat release the seek hold
            // and snap the bar back. So the subtitle rides forward to settle on the LAST
            // reload, unless a newer subtitle pick supersedes it.
            //
            // What this reload changed is playing all the same, and it is the stream a failed
            // next reload falls back to. The audio pick is remembered now, and the subtitle
            // rides forward as the one already standing, so that failure restores nothing
            // older than this session and names only the pick that failed.
            guard !pendingReload.changesTracks else {
                if pendingReload.audio == nil, let audio = intent.audio {
                    persistTrackSelection(.audio(languageCode: audio.pick.languageCode))
                }
                if pendingReload.subtitle == nil, let subtitle = intent.subtitle {
                    pendingReload.subtitle = landed(subtitle)
                }
                return
            }
            if let audio = intent.audio {
                persistTrackSelection(.audio(languageCode: audio.pick.languageCode))
            }
            if let subtitle = intent.subtitle {
                await settleSubtitle(subtitle)
                // A declined burn-in's scrim, raised only now — the rollback carrying the
                // record is the reload that just landed, and its own optimistic clear is
                // behind us. Nothing carries the record forward from here: a pick queued
                // during the rollback took its dimension, and with it the record.
                if let record = subtitle.reportOnLand { trackSwitchFailure = record }
            }
        case .abandoned:
            // The reload never ran (the player is exiting) — quietly restore the checkmarks
            // so no menu shows a track that isn't playing.
            restoreSelections(audio: intent.audio, subtitle: intent.subtitle)
        case .fellBack:
            // Playback resumed on the previous stream: restore the checkmarks and surface
            // the failure scrim (retry / keep current track). One scrim per reload, so a
            // merged pick reports the audio dimension — the louder of the two; a
            // position-only reload reports nothing, as it never did.
            restoreSelections(audio: intent.audio, subtitle: intent.subtitle)
            if let audio = intent.audio {
                trackSwitchFailure = TrackSwitchFailure(audio: audio)
            } else if let subtitle = intent.subtitle {
                // A rollback is not a user pick, so its own failure is never the scrim's
                // subject: when the rollback of a declined burn-in falls back too, the scrim
                // still names the burn-in the user asked for and the track it stayed on.
                trackSwitchFailure = subtitle.reportOnLand ?? TrackSwitchFailure(subtitle: subtitle)
            }
        case .failed:
            break   // phase == .failed — the general error scrim owns the surface
        }
    }

    /// The optimistic picks, put back after a reload that never landed. Per dimension rather
    /// than per intent: a failed run restores from two intents at once (the one that failed
    /// and whatever was queued behind it), and only the older `previous` of each dimension is
    /// the selection that actually stood.
    /// `change` as the next reload carries it once its own reload has landed: the pick is what
    /// the session shows, so it is also what to go back to. A burn-in the server declined is
    /// not on screen, and keeps the subtitle from before it.
    private func landed(_ change: PendingReload.SubtitleChange) -> PendingReload.SubtitleChange {
        let declined = change.pick.map { $0.isBurnedIn && !serverBurnsInSubtitle(at: Self.subtitleIndex(of: $0)) } ?? false
        return PendingReload.SubtitleChange(
            pick: change.pick, previous: declined ? change.previous : change.pick, reportOnLand: change.reportOnLand)
    }

    private func restoreSelections(audio: PendingReload.AudioChange?, subtitle: PendingReload.SubtitleChange?) {
        if let audio { selectedAudioTrack = audio.previous }
        if let subtitle {
            selectedSubtitleTrack = subtitle.previous
            restoreSidecarSubtitle(subtitle.previous)
        }
    }

    /// What a LANDED reload owes the subtitle it was built around.
    private func settleSubtitle(_ change: PendingReload.SubtitleChange) async {
        let target = change.pick
        let index = Self.subtitleIndex(of: target)
        // A burn-in is the one pick whose success the client can't see: the subtitle lives
        // inside the video pixels, so a server that quietly declined to paint it looks
        // exactly like one that did. Ask the fresh session what it actually agreed to.
        if let target, target.isBurnedIn, !serverBurnsInSubtitle(at: index) {
            // The declined session was still negotiated FOR a burn-in — video stream copy
            // off, a full re-encode with nothing to show for it — so the rollback re-resolves
            // rather than merely restoring the overlay, or the wasteful session outlives the
            // failed pick. Leaving the dead index recorded would also make the next switch
            // ask for it again. No recursion: the fallback is never a burn-in.
            let fallback = change.previous.flatMap { $0.isBurnedIn ? nil : $0 }
            // `previous: fallback`, not the declined target: if the rollback ALSO fails, the
            // menu and the overlay must land on the fallback the scrim names — which is what
            // lets the scrim's retry of the burn-in pass `track != selectedSubtitleTrack`.
            pendingReload.merge(subtitle: fallback, previous: fallback)
            // The scrim rides the rollback rather than going up here: the rollback clears
            // `trackSwitchFailure` optimistically like any other pick, so a record written
            // now would be wiped before anyone saw it.
            pendingReload.subtitle?.reportOnLand = TrackSwitchFailure(declined: target, fallback: fallback)
            return
        }
        // The whole point of queueing a text pick: the URLs it fetches belong to the session
        // this reload just opened, not the one it replaced.
        pendingSubtitlePick = SubtitlePick(track: target)
        if let target, !target.isBurnedIn, let streamIndex = target.id.jellyfinStreamIndex {
            await activateSidecarSubtitle(target, index: streamIndex)
            return
        }
        if target == nil {
            // Off landing on a fresh session: the overlay was dropped optimistically when the
            // pick was queued, but a reload that superseded a text pick can have re-installed
            // one under it (`applyTranscodeDefaultSubtitle`, `populateTranscodeMenus`).
            subtitleDisplay.clear()
        }
        subtitleLanded(target)
    }

    /// Re-resolve a fresh transcode session resuming at `resume`, reusing the engine so
    /// its video layer + audio session stay live (the surface holds the last frame
    /// through the swap instead of blinking to black). Called only by
    /// `drainPendingReloads`, which is where the indices and the resume point come from.
    /// Costs a brief re-buffer — the server re-encodes around the new anchor.
    private func reloadTranscode(
        _ intent: PendingReload,
        resumeAt resume: CMTime,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        generation: Int
    ) async -> TrackSwitchOutcome {
        // Cancellation shield: every scrub surface cancels its in-flight commit when
        // newer input lands (`scrubCommitTask?.cancel()`, `SeekCommitCoalescer`), and
        // that cancellation must not ride into a half-done reload — by this point the
        // outgoing encode job is dead, the surface is frozen and the phase is pinned
        // to .loading, so dying mid-flight strands the scrim with nothing left to
        // emit a recovering beat. Run the reload on its own task so it always reaches
        // an outcome; the ONLY abort signal is the exit fence (`isExiting`, checked
        // at every await via `checkStillActive`), which `beginExit()` arms
        // synchronously before `stop()` runs.
        await Task {
            await performTranscodeReload(
                intent,
                resumeAt: resume,
                audioStreamIndex: audioStreamIndex,
                subtitleStreamIndex: subtitleStreamIndex,
                generation: generation
            )
        }.value
    }

    /// **The standing session ends where the app decides to reload, not where the engine
    /// gets around to it.** The engine's stamp can only advance inside `load()`, which is
    /// several awaits and (on device) several seconds away: the encode kill, the stop
    /// report, the whole re-resolve. For that entire window the OUTGOING `AVPlayerItem` is
    /// still mounted and still publishing — beats at the pre-scrub clock, and its own
    /// failure on the playlist whose ffmpeg job this reload just killed. Both were adopted,
    /// because both carried the session that was still active.
    ///
    /// So the rule is the app's to state: `activeSession` goes to nil here, at the decision
    /// (nil already means "nothing published is ours" — `stop()` uses it that way), and
    /// `loadAndPlay` installs the replacement when `load()` returns. The only path that puts
    /// the OLD stream back on screen — `fallBackAfterFailedSwitch`, after a failed
    /// re-resolve — puts its session back with it; an exit through this window is `stop()`'s.
    /// `generation` is the DRAIN's, captured before it claimed the intent — never re-read
    /// here. A `resetForReplay` landing in the MainActor hop into this task would otherwise
    /// hand the reload the replacement's generation, and every fence below would wave through
    /// a load of the previous episode's stream at the previous episode's indices.
    private func performTranscodeReload(
        _ intent: PendingReload,
        resumeAt resume: CMTime,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        generation: Int
    ) async -> TrackSwitchOutcome {
        guard let item = playingItem else {
            // The reload is not happening, and `drainPendingReloads` drops the intent on any
            // non-`.completed` outcome — so a hold armed at it now points at a place nothing
            // will play: hand the bar and the resume point back to whatever stream is running.
            handBackSeekHold()
            return .abandoned
        }

        // The decision point — see the doc above. Everything the outgoing media publishes
        // from here on describes a stream this player has already walked away from, and the
        // id is kept so the trace can still name what was superseded and the fallback can put
        // it back.
        let superseded = activeSession
        activeSession = nil
        let closingPlaySession = resolved?.playSessionID

        // Freeze the current frame at the moment of the swap — the frosted cover
        // frosts over it while the new transcode buffers, and the pause stops the outgoing
        // audio from playing on under the cover; the next `play()` restores it, including
        // the no-reload fallback resume after a failed switch. The snapshot
        // (not the layer) is what actually holds the frame: `replaceCurrentItem` can
        // flush AVPlayerLayer to black (see `AVKitVideoLayerHost.onFreezeReady`).
        // Taken BEFORE the pause's await so the frame on screen is the live one.
        freezeVideoSurface()
        // Every write below belongs to THIS session, and every await before them can
        // resume in one that replaced it: a reload parked across an episode handoff used
        // to raise the reload scrim over playing video and re-arm PlaybackStart on a
        // session that had already reported it. Fenced by the same `catch` the load is.
        do {
            await engine?.pause()
            try checkStillActive(generation: generation)
            // A reload over a live frame, not a cold start: every scrim and gate reads the
            // difference off the cover.
            surface = .loading(.reload(intent))
            // The outgoing stream's buffer is meaningless for the new transcode —
            // showing it would advertise instant seeks the reload can't honor.
            bufferedTo = nil
            // Kill the outgoing encoding FIRST (the replacement job must not fight
            // an abandoned one for the source file), then close the outgoing session.
            // The replacement is a brand-new play session that reports and kills on its
            // own terms from the moment it resolves (`SessionReporter.begin(session:)`).
            // Trade-off: if the re-resolve FAILS, the silent fallback
            // resumes the old stream on a dead encoding — it plays out its buffer
            // and may stall into the failure scrim, which is still strictly better
            // than every successful reload livelocking.
            //
            // The other cost of this order, and why it stays anyway: the outgoing item is still
            // attached for the whole re-resolve, playing a playlist whose ffmpeg job just died —
            // so it can fail on its own (device-confirmed: `CoreMediaErrorDomain -19602` on the
            // session's `master.m3u8`). Deferring the kill until after the resolve would trade a
            // cosmetic failure for the encode contention the comment above was written for, which
            // is device-diagnosed and unrecoverable. It costs nothing instead, because the session
            // was closed above: that failure — and every ordinary beat the abandoned item keeps
            // publishing at the pre-scrub clock — carries a session no longer active, so `handle`
            // drops it.
            let boundary = elapsed()
            await reporter.stopEncodingIfNeeded()
            try checkStillActive(generation: generation)
            // The stop report names the reporter's current session — which is the REPLACEMENT's
            // after a handoff, so a stale reload reporting here would close a session that just
            // opened.
            await reporter.reportStoppedIfNeeded(at: lastPosition)
            try checkStillActive(generation: generation)
            // The boundary the whole reload trail hangs off: after this line the outgoing
            // ffmpeg job is dead and nothing has replaced it yet. The play session is named in
            // clear so a later failure log can be read against the URL it carries — the abandoned
            // stream and its replacement differ by nothing else — and the elapsed time is what
            // separates "the kill was slow" from "the re-resolve was".
            Log.playback.info(
                """
                reload boundary: superseded=\(superseded?.id.description ?? "none", privacy: .public) \
                playSession=\(closingPlaySession ?? "—", privacy: .public) \
                killed+reported in \(SessionDiagnostics.millis(self.elapsed() - boundary), privacy: .public)ms, \
                re-resolving at \(CMTimeGetSeconds(resume), format: .fixed(precision: 1), privacy: .public)s
                """
            )
            // The reload dispatches a fresh engine.play() below (via beginPlayback →
            // loadAndPlay), which re-arms the startup clock, and opens a session whose
            // delivery is its own: neither of the outgoing session's readings may linger.
            diagnostics.reset()

            try await beginPlayback(
                item: item,
                startTime: resume,
                audioStreamIndex: audioStreamIndex,
                subtitleStreamIndex: subtitleStreamIndex,
                reusingEngine: true,
                superseding: superseded?.id,
                generation: generation
            )
            return .completed
        } catch is CancellationError {
            // Exit — or the session handoff `resetForReplay` performs — raced the reload;
            // `stop()` already owns the teardown, and the drain's own generation check drops
            // the intent without touching the session that replaced this one. The shield in
            // `reloadTranscode` guarantees those are the only cancellation sources; verify
            // it, because a bare `.abandoned` restores no state and a NON-exit cancellation
            // would strand the .loading scrim forever.
            guard isExiting || generation != sessionGeneration else {
                return await fallBackAfterFailedSwitch(
                    .unexpected("transcode reload cancelled mid-flight",
                                underlying: AnySendableError(CancellationError())),
                    restoring: superseded
                )
            }
            return .abandoned
        } catch let error as AppError {
            return await fallBackAfterFailedSwitch(error, restoring: superseded)
        } catch {
            Log.playback.error("transcode reload failed: \(error.networkDiagnostic)")
            return await fallBackAfterFailedSwitch(
                .unexpected("transcode reload failed", underlying: AnySendableError(error)),
                restoring: superseded
            )
        }
    }

    /// The design's "failures are loud, fallbacks are silent": when the re-resolve
    /// failed BEFORE the reused engine reloaded, the previous stream is still
    /// mounted — just paused — so resume it instead of killing playback, and let
    /// the failure scrim offer a retry. The reload already reported the outgoing
    /// session stopped, so the resumed stream's next `.playing` beat reopens it
    /// with a fresh start — the server simply sees that session play again. Its
    /// encode stays killed, and so does its keepalive.
    ///
    /// If the failure hit at/after `engine.load`, `beginPlayback` already tore the
    /// engine down — nothing left to resume, so surface the fatal overlay exactly
    /// like before.
    ///
    /// `restoring` is the session `performTranscodeReload` closed when it decided to reload.
    /// Wherever the old engine is still mounted — the resume below, and the exit that leaves it
    /// on screen for the slide-out — that session goes back with the stream, or it would play on
    /// with every beat dropped: a frozen clock over moving video. A nil engine is the other
    /// case: `beginPlayback` already tore it down and `tearDownEngine` closed the session for
    /// good, so there is nothing to restore it to.
    private func fallBackAfterFailedSwitch(
        _ error: AppError,
        restoring standing: LiveSession?
    ) async -> TrackSwitchOutcome {
        if engine != nil { activeSession = standing }
        // Exit can race the failed switch: beginExit() lands while the re-resolve is
        // suspended, and a real (non-cancellation) error then skips beginPlayback's
        // checkStillActive guards entirely. Resuming here would restart audio under
        // a dismissed player — stop() owns the teardown, so just walk away.
        guard !isExiting else { return .abandoned }
        guard let engine else {
            // The reload froze the surface before tearing the engine down; nothing will
            // emit a live beat now, so release the held frame here or it outlives the
            // failure (and an in-place retry would play under a pinned stale snapshot).
            unfreezeVideoSurface()
            surface = .failed(error)
            await audioSession.deactivate()
            return .failed
        }
        // The reload never happened, so the OLD stream resumes, and it takes the seek merged
        // into the reload: the user asked for that place, not for the track that was refused.
        // A hold on a seek the engine already took is already the engine's.
        if let target = flight?.hold?.target, target != seekInEngine {
            seekInEngine = target
            await engine.seek(to: target)
        }
        surface = .playing
        // Resume from the STANDING intent, not from a hardcoded play: the failed reload's
        // window is long enough for the user to have paused inside it (lock screen, the
        // transport button), and overwriting that would restart audio nobody asked for.
        if engineShouldPlay { await engine.play() } else { await engine.pause() }
        return .fellBack(error)
    }

    // MARK: - Private

    /// Consumes `engine`'s beats until its stream finishes or this subscription is
    /// replaced — and replacing ENDS the outgoing one first. An orphaned consumer only
    /// stops when the OLD engine's stream finishes, which is teardown's job, so leaving
    /// it standing is what keeps a replaced engine retained and beating.
    private func subscribe(to engine: any PlaybackEngine) {
        stateTask?.cancel()
        let stream = engine.state
        stateTask = Task { [weak self] in
            for await beat in stream {
                await self?.handle(beat, from: engine)
            }
        }
    }

    /// The two identity questions a beat has to answer, and they are different questions.
    ///
    /// The ENGINE: cancellation is not synchronous, so a beat already pulled from a replaced
    /// engine's stream can still be waiting for its MainActor hop when the replacement is
    /// installed, and adopting it would report the dead engine's phase and position against
    /// the live one.
    ///
    /// The SESSION within that engine: a reload keeps the engine, so engine identity says
    /// nothing about which media a beat describes. The stamp does, and it is applied where the
    /// beat is PUBLISHED — which is what makes it survive the stream's buffer and the hop that
    /// every flag-based answer to the same question loses to.
    private func handle(_ beat: PlaybackBeat, from engine: any PlaybackEngine) async {
        guard self.engine === engine else { return }
        // Ahead of the session gate, deliberately: the watchdog is a silence budget, and a
        // superseded session's beat is still proof the engine is alive. It never adopts a
        // position — see `publish`.
        if seekHold != nil { armSeekHoldWatchdog() }
        guard beat.session == activeSession?.id else { return }
        await handle(beat.state)
    }

    /// The ONE writer of `currentPosition` for engine beats — every `.playing`/`.paused`/
    /// `.buffering` position goes through here so the in-flight `seekHold` can't be
    /// bypassed by one branch. Everything else about the beat (phase, duration, buffered,
    /// reporting) is the caller's and is unaffected.
    ///
    /// While a hold stands the two published positions come apart, along the seam
    /// `PositionProvenance` cuts:
    ///  • `.stale` — the engine's clock, still behind its own seek. Written nowhere: it is the
    ///    pre-seek position, and showing it is the scrub snap-back itself.
    ///  • `.projected` — the engine's forward estimate off the committed target (its
    ///    pre-seek target echo). Written
    ///    to `currentPosition` ONLY: the picture really is running from the target, so the bar
    ///    must advance with it instead of freezing for the whole hold. Not to `lastPosition`
    ///    — the resume point stays the committed target until an observed clock confirms one,
    ///    so a dismissal mid-reload records where the user seeked TO, not a guess about how
    ///    far the guess has run.
    ///  • `.observed` — the engine owns the position again: release, and write both.
    ///
    /// **The rule, stated once, and it is the same with or without a hold armed:** `.observed`
    /// writes both, `.projected` writes `currentPosition` only, `.stale` writes nothing. The
    /// hold decides who ends the window, never who may be believed — and the no-hold route is
    /// not a safe place to relax it. A `.projected` beat with no hold is the engine's guess off
    /// a seek the VM never committed (a PiP/remote scrub, an engine-internal re-anchor, or a
    /// hold `armSeekHoldWatchdog()` already dropped while the engine is still projecting),
    /// and writing it to `lastPosition` persists a fabricated extrapolation as the resume point.
    ///
    /// The watchdog is not one of the exits here. It fires on elapsed time, in the windows
    /// where no beat arrives at all, and it releases WITHOUT a position for exactly the reason
    /// `.stale` is dropped on every route: the last thing an engine says before it goes quiet
    /// is the clock the unresolved seek moved away from, and adopting it is the snap-back the
    /// hold existed to prevent.
    ///
    /// The split the callers must respect: USER-FACING surfaces (the bar, Now Playing) read
    /// the held clock (`currentPosition`), while `playbackInfo.reportStart`/`reportProgress`
    /// report the engine's RAW position — the server's session clock must stay honest even
    /// while the UI is pinned. `reportStopped` is the exception that proves it: it reports
    /// `lastPosition`, which IS the target while a hold stands, because a dismissal
    /// mid-reload has to resume where the user seeked to.
    private func publish(position: CMTime, provenance: PositionProvenance) {
        // An invalid/indefinite CMTime is not a position (AVPlayer before the item's duration
        // resolves). Dropped HERE, ahead of the hold, so no route reaches
        // `currentPosition` with a NaN the bar's fraction, the remaining-time label and the
        // resume point would all inherit.
        guard CMTimeGetSeconds(position).isFinite else { return }
        guard let hold = seekHold else {
            // No hold does not make a beat any more believable than the engine said it was.
            // `.stale` is the position an unresolved seek moved AWAY from — writing it is the
            // scrub snap-back with the hold merely absent — and `.projected` is still a guess
            // off a target: display-safe, so the bar follows it, but never a resume point.
            switch provenance {
            case .stale: return
            case .projected: currentPosition = position
            case .observed:
                lastPosition = position
                currentPosition = position
            }
            return
        }
        switch hold.absorb(provenance: provenance) {
        case .hold:
            // The bar follows the engine's own projection off the target and freezes on a
            // clock that is still behind it. `lastPosition` follows neither: until an observed
            // clock lands, the committed target is the only defensible resume point.
            if provenance == .projected {
                currentPosition = position
                // `.projected` is display-safe by contract: the picture is at, or running from,
                // this position. So the flight has stopped hiding a jump — the honest position
                // is the published clock again, and the concrete indicator stops claiming the
                // video sits at A for the whole (multi-second, on a reload) settle.
                if flight?.stage == .committed { flight?.progress = .landing }
            }
        case .release:
            // The one release that carries a position: `.observed` is the engine's own clock
            // with no seek of its own outstanding, so it owns both the bar and the resume point
            // from here.
            releaseSeekHold()
            lastPosition = position
            currentPosition = position
        }
    }

    /// Whether a playing or paused beat takes the buffering scrim down. A beat from before a
    /// seek the player still holds does not: the picture it reports is the one the seek is
    /// leaving, and the bar is still drawing the jump. A reloaded stream's first frame always
    /// does, since the wait it ends was the old stream's.
    private func clearsStall(_ provenance: PositionProvenance, firstAfterReload: Bool) -> Bool {
        firstAfterReload || provenance != .stale || seekHold == nil
    }

    /// The shared half of the two LIVE beats: a beat that proves the surface is rendering,
    /// playing or not. Releases the held frame, and decides whether the surface may leave
    /// `.loading` — `.playing` always may (frames are moving), a `.paused` beat only when it is
    /// the reload's first, which is a SESSION question and belongs here rather than smuggled
    /// out of a rendering helper's return value.
    ///
    /// Returns whether this was the reload's first live beat.
    @discardableResult
    private func noteLiveBeat(framesMoving: Bool) -> Bool {
        // The exit fence is `unfreezeVideoSurface()`'s and it belongs there — while dismissing,
        // the frozen frame is the card's, not this session's, and nothing may uncover it.
        let firstAfterReload = activeSession?.awaitsFirstLiveBeat == true && !isExiting
        // `Surface` and `LiveSession` are not Equatable, so an unchanged write still notifies
        // every reader of the phase, on every beat.
        if activeSession?.awaitsFirstLiveBeat == true { activeSession?.awaitsFirstLiveBeat = false }
        unfreezeVideoSurface()
        if framesMoving || firstAfterReload, phase != .playing { surface = .playing }
        if firstAfterReload {
            // Closes the trail the session transition opened: which transport the reloaded
            // session came back on, and what the surface did with it. A reload that never
            // happened has nothing armed here, so it cannot print a line about one.
            Log.playback.info(
                """
                reload's first live beat: \(framesMoving ? "playing" : "paused", privacy: .public) \
                phase=\(String(describing: self.phase), privacy: .public)
                """
            )
        }
        return firstAfterReload
    }

    /// The reporting half of a live beat: a Jellyfin session reports to the server (see
    /// `SessionReporter.reportLiveBeat` for `opensSession`), an SMB one persists its position.
    private func reportLiveBeat(position: CMTime, isPaused: Bool, opensSession: Bool) async {
        guard let resolved else {
            // SMB/local: no server session, so the beat persists the position locally instead
            // (same throttle; a pause right before dismissal is covered by stop()'s final save,
            // gated only on a nonzero position — see stop()).
            if fileSession != nil { saveSMBResumeThrottled() }
            return
        }
        if await reporter.reportLiveBeat(position: position, isPaused: isPaused,
                                         opensSession: opensSession) {
            // The session is live: ffmpeg is running, so probe what it's actually doing to the video.
            diagnostics.startDeliveryProbe(for: resolved)
        }
    }

    /// Every beat here has already proved it belongs to the live engine AND the live session
    /// (`handle(_:from:)`), so there is nothing left to gate on: a reload's outgoing beats, a
    /// dying engine's trailing ones and a superseded item's late callbacks never arrive.
    private func handle(_ state: PlaybackState) async {
        // NOTE: do NOT gate the whole handler on `resolved` here. The SMB/local path
        // (`start(fileItem:)`) leaves `resolved` nil but still drives phase/position/
        // track/buffering beats through this surface. Each Jellyfin *reporting* call
        // below is gated on `resolved` individually instead — so a local session
        // updates the UI but never reports progress to a server it has none of.
        switch state {
        case .idle, .loading:
            break
        case .ready(_, let tracks, let engineChapters):
            // For a transcode the menus are the server's FULL track list
            // (populated at resolve); the engine only sees the one baked-in
            // rendition, so don't let it overwrite them. Direct-play has every
            // track in the stream, so the engine's inventory is authoritative.
            // The SMB path (resolved == nil) is direct-play by nature: the engine's
            // inventory is authoritative and there are no external server subs to append.
            //
            // Track inventory resolves asynchronously (AVKit loads media
            // selection groups off the actor), so .ready can land *after*
            // .playing. Only publish the tracks — never regress phase back to
            // .loading, or the spinner would reappear over a playing video.
            if fileSession != nil, fileChapters.isEmpty { fileChapters = engineChapters }
            if let resolved, resolved.method == .transcode, let stream = currentAudioStreamIndex,
               let channels = tracks.playingAudioChannels, transcodeChannelsHeard[stream] != channels {
                transcodeChannelsHeard[stream] = channels
                listTranscodeAudio(of: resolved)
            }
            if resolved?.method != .transcode {
                availableAudioTracks = fileSession == nil
                    ? tracks.audio : PlayerTrackMenus.fileAudioTracks(engineTracks: tracks.audio, delivery: fileDelivery?.facts)
                let subtitleMenu = PlayerTrackMenus.directPlaySubtitleMenu(
                    engineTracks: tracks.subtitles,
                    resolved: resolved,
                    fileExternals: subtitleFileTracks
                )
                availableSubtitleTracks = subtitleMenu.tracks
                subtitleRowIDsByStream = subtitleMenu.rowIDsByStream
                // Reflect the engine's default selection so the menus show a
                // checkmark on the track that's actually playing. Don't clobber
                // a choice the user already made (a late/duplicate .ready).
                if selectedAudioTrack == nil {
                    selectedAudioTrack = availableAudioTracks.first { $0.id == tracks.selectedAudioID }
                }
                // Adopt the engine's own subtitle pick only when the engine is what
                // draws — the SAME predicate `directPlaySubtitleTracks` built the menu
                // from, so the two can never disagree. When we render every subtitle
                // ourselves (`engineSubtitlesDisabled`) its "selection" is a phantom
                // that would tick a row nothing is drawing.
                if PlayerTrackMenus.engineRendersSubtitles(resolved), let engineID = tracks.selectedSubtitleID {
                    // Looked up in the PUBLISHED menu, not the raw inventory: the rows
                    // are already normalized (the chip shows `displayName` directly, so
                    // a raw adoption would flash "SubRip" while the menu reads
                    // "English"), and only a row that exists can be ticked.
                    if let row = availableSubtitleTracks.first(where: { $0.id == engineID }) {
                        if selectedSubtitleTrack == nil {
                            selectedSubtitleTrack = row
                            subtitleLanded(row)
                        }
                    } else if resolved != nil {
                        // The engine auto-selected a stream WE draw client-side — its
                        // menu row carries a `.jellyfinStream` id, so no row matches.
                        // Left alone it would paint a second copy under our overlay
                        // (the double-subtitle bug, in the one shape
                        // `engineSubtitlesDisabled` can't cover: an item with image subs
                        // keeps engine subtitle rendering on).
                        await engine?.setSubtitleTrack(nil)
                    }
                }
                // First inventory only: steer the engine's own picks toward the
                // user's Jellyfin language preferences (AVKit selects by system
                // language, not server config). Duplicate/late .ready beats and
                // post-switch reloads skip it. No-op when resolved == nil (SMB):
                // applyServerPreferredTracks guards on `resolved`.
                if !didApplyPreferredTracks {
                    didApplyPreferredTracks = true
                    await applyServerPreferredTracks()
                }
            }
        case .playing(let position, let duration, let buffered, let provenance):
            let firstAfterReload = noteLiveBeat(framesMoving: true)
            // First `.playing` beat of this session: land the startup metric and the open's
            // record, consuming the stopwatch so a later `.playing` (resume-from-pause,
            // post-stall) never overwrites them. A no-op when this beat isn't the first.
            diagnostics.notePlaying()
            isPlaying = true
            if clearsStall(provenance, firstAfterReload: firstAfterReload) { stall.clear() }
            publish(position: position, provenance: provenance)
            applyDuration(duration)
            bufferedTo = buffered
            if hasKnownDuration, !isExiting {
                scrubPreviews.scheduleWarmup(
                    at: { [weak self] in
                        guard let self, self.hasKnownDuration else { return nil }
                        let dur = CMTimeGetSeconds(self.currentDuration)
                        let pos = CMTimeGetSeconds(self.concretePosition)
                        return pos.isFinite ? .seconds(min(max(pos, 0), dur)) : .zero
                    },
                    targetPixelHeight: { [weak self] in self?.previewTargetPixelHeight ?? 360 },
                    on: clock
                )
            }
            if provenance == .observed { skipEmptyStretch(at: position) }
            showOnLockScreen(position: currentPosition, duration: duration, playing: true)
            // Jellyfin: report to the server session. SMB: persist the position locally —
            // same beat, same ~10s throttle discipline as the progress report.
            await reportLiveBeat(position: position, isPaused: false, opensSession: true)
        case .paused(let position, let duration, let buffered, let provenance):
            // A LIVE beat like `.playing`: a paused AVPlayer still renders the frame it seeked
            // to, so this releases the held frame — and when it is the reload's first live
            // beat it also takes the cover down and opens the session for reporting. `.playing`
            // as a phase means "the surface is live", not "frames are moving": the transport
            // glyph reads `desiredPlaying`.
            let firstAfterReload = noteLiveBeat(framesMoving: false)
            isPlaying = false
            if clearsStall(provenance, firstAfterReload: firstAfterReload) { stall.clear() }
            publish(position: position, provenance: provenance)
            applyDuration(duration)
            bufferedTo = buffered
            showOnLockScreen(position: currentPosition, duration: duration, playing: false)
            await reportLiveBeat(position: position, isPaused: true, opensSession: firstAfterReload)
        case .buffering(let position, let duration, let buffered, let provenance):
            // Phase and isPlaying are untouched: the surface stays up and the
            // user's intent is still "playing" — only the stall flag changes,
            // driving the light scrim. No progress report either: the position
            // isn't advancing, and a beat here could race reportStart.
            //
            // A seek fetch is real by construction, so its scrim shows immediately (no 400ms
            // gap with a bare paused glyph). Two independent ways to know one is in flight,
            // and both are needed:
            //
            //  • The LABEL. A beat that is not `.observed` is the engine saying its own seek is
            //    unresolved: AVKit's fetch under an open window. This covers a commit of ours without consulting the hold, and
            //    a seek we never issued but the engine did know about.
            //  • The JUMP. AVKit's PiP and `AVPlayerViewController` scrub the AVPlayer
            //    DIRECTLY, never through `seek(to:)`, so `inFlightSeeks` stays 0 and the
            //    resulting fetch is honestly labelled `.observed` — the engine has no idea a
            //    seek happened. A position discontinuity is the only evidence left.
            //
            // Contiguous `.observed` beats (mid-stream underruns, the momentary
            // evaluating-buffering flicker after an in-buffer resume) match neither and keep
            // the debounce, so they can't flash the scrim.
            let isSeekFetch = provenance != .observed
                || abs(CMTimeGetSeconds(position) - CMTimeGetSeconds(currentPosition)) > 2
            publish(position: position, provenance: provenance)
            applyDuration(duration)
            bufferedTo = buffered
            if isSeekFetch {
                stall.raiseNow()
            } else {
                stall.arm()
            }
        case .ended:
            isPlaying = false
            desiredPlaying = false    // nothing left to resume; a terminal beat ends the intent too
            stall.clear()
            // Auto-advance: capture the target episode NOW and raise the loading veil
            // synchronously — both before the `await` below can yield. Capturing the id
            // pins the advance to THIS episode's neighbor: a manual prev/next during the
            // await would repoint `adjacentEpisodes`, so a late read would skip the wrong
            // way (or double-skip). Raising `.loading` here also stops `phase` lingering
            // at `.playing` + `isPlaying == false` across the hand-off — that flashed the
            // paused scrim before the next episode loaded (device-reported "pauses then
            // advances"). The veil then rides continuously through `resetForReplay`/`start`
            // into the next episode: one cover, no pause scrim, and (on the floor) no HUD.
            let advanceTarget = canAutoAdvance ? adjacentEpisodes.next?.id : nil
            let endedSession = sessionGeneration
            if advanceTarget != nil {
                coverLoading()
            } else if !isExiting {
                // A movie or series finale ended with nowhere to go: dismiss the player
                // (`AppModel.runPlayer` watches this and closes it) rather than
                // leaving a stranded paused glyph on the last frame. Flip it BEFORE the
                // await so the paused overlay (gated on !playbackDidComplete) never paints
                // in the gap before the dismiss lands.
                succession.complete()
            }
            // SMB mirror of the stop report: a finished file restarts fresh. Clear the
            // session (nil'ing the id) BEFORE the store clear so stop()'s final save (the
            // dismiss lands right after) can't resurrect the position this just cleared;
            // `clearSMBSession` also awaits a stale throttled save so it can't outrun it.
            if let session = fileSession {
                let resumeKey = session.resumeKey
                await clearSMBSession()
                await fileResumeStore.clear(resumeKey)
            }
            await reporter.reportStoppedIfNeeded(at: lastPosition)
            // Deferred onto a fresh task so the in-flight `.ended` beat unwinds the engine's
            // state loop before the swap tears it down. Only while this episode's session still
            // stands: a Next pressed during the stop report has already swapped it out, and
            // advancing again would reopen the episode it is playing.
            if let advanceTarget, endedSession == sessionGeneration {
                Task { [weak self] in await self?.replacePlayback(with: advanceTarget) }
            }
        case .failed(let error):
            isPlaying = false
            desiredPlaying = false    // nothing left to resume; a terminal beat ends the intent too
            stall.clear()
            // A terminal beat also releases any held frame: no live beat will ever arrive to
            // do it, and a stale snapshot must not sit latched under the error scrim into a
            // retry. Still fenced while exiting, where the freeze is the dismissal's, not
            // this session's.
            unfreezeVideoSurface()
            surface = .failed(Self.map(error))
            // Nothing plays this stream again: a retry resolves a new session.
            await reporter.stopEncodingIfNeeded()
        }
    }

    /// Builds the audio/subtitle menus from the server's full track list (used
    /// on the transcode path) and marks the active rendition. Track `id` is the
    /// source stream index — `selectAudioTrack`/`selectSubtitleTrack` feed it
    /// straight back to the server as `AudioStreamIndex`/`SubtitleStreamIndex`.
    ///
    /// Image subtitles (PGS/VobSub) are INCLUDED here, marked `isBurnedIn` —
    /// `DeviceProfileTranslator` declares them `.encode`, so the only way the
    /// server can deliver one is burned into the video. Picking one in
    /// `selectSubtitleTrack` re-resolves (like an audio switch), never happens by
    /// default (`applyTranscodeDefaultSubtitle` skips burned-in defaults — opt-in
    /// only), and forces a full re-encode (possibly HDR→SDR; jellyfin-tizen#202).
    private func populateTranscodeMenus(from resolved: ResolvedPlayback, support: AVPlayerSupport) {
        // The transcode profile's audio list: the HLS transcode stream-copies these and
        // re-encodes anything else to AAC (capped at 7.1).
        transcodeCopiedAudio = Set(support.hlsAudioCodecs.map(\.rawValue))
        listTranscodeAudio(of: resolved)
        availableSubtitleTracks = resolved.mediaStreams
            .filter { $0.kind == .subtitle }
            .map(PlayerTrackMenus.subtitleTrack(from:))

        // The LISTS always rebuild — a reload can change what the server offers — but a
        // dimension with a pick already queued belongs to that pick, not to the indices this
        // reload resolved with. `beginPlayback` runs on every reload, so without this a pick
        // made during R1 would read the OLD track for the whole of R2.
        if pendingReload.subtitle == nil {
            selectedSubtitleTrack = availableSubtitleTracks.first { $0.id == currentSubtitleStreamIndex.map(TrackID.jellyfinStream) }
        }
    }

    /// The audio rows of a transcode, and the tick on the one the stream was resolved with. A
    /// pick already queued keeps the tick: see `populateTranscodeMenus`.
    private func listTranscodeAudio(of resolved: ResolvedPlayback) {
        availableAudioTracks = PlayerTrackMenus.transcodeAudioTracks(
            streams: resolved.mediaStreams, copied: transcodeCopiedAudio, heard: transcodeChannelsHeard)
        if pendingReload.audio == nil {
            selectedAudioTrack = availableAudioTracks.first { $0.id == currentAudioStreamIndex.map(TrackID.jellyfinStream) }
        }
    }

    private static func map(_ error: PlaybackError) -> AppError {
        switch error {
        case .assetNotPlayable:
            return .playback(.decodeFailed)
        case .networkStalled:
            return .playback(.resourceUnavailable)
        case .loadTimedOut:
            return .playback(.startupTimedOut)
        case .unknown:
            return .playback(.decodeFailed)
        }
    }
}

#if DEBUG
extension PlayerViewModel {
    /// What the debug panel shows now. The panel asks again every 750 ms while it is open.
    public func debugPanel() async -> PlaybackDebugPanel {
        let engine = await engine?.debugSnapshot() ?? .empty
        let bridge = await fileDelivery?.activity()
        let source: PlaybackDebugPanel.Source = if let resolved {
            .jellyfin(resolved, diagnostics.transcodeDelivery, probeExhausted: diagnostics.deliveryProbeExhausted)
        } else if let fileDelivery {
            .file(fileDelivery.facts)
        } else {
            .opening
        }
        let burnsIn = selectedSubtitleTrack?.id.jellyfinStreamIndex.map(serverBurnsInSubtitle(at:)) ?? false
        return PlaybackDebugPanel(.init(
            source: source, open: diagnostics.lastOpen, startupMillis: diagnostics.startupMillis,
            engine: engine, bridge: bridge, audio: selectedAudioTrack, subtitle: selectedSubtitleTrack,
            serverBurnsInSubtitle: burnsIn, drawsSubtitlesItself: subtitleRenderer != nil,
            sidecar: sidecarSubtitleInfo))
    }
}

// MARK: - Preview support

/// A view model frozen in a live `.playing` state with representative tracks, for the
/// HUD `#Preview`s (`PlayerControlsView`). No engine, no network: the display fields are
/// set directly. The injected deps are inert stubs never exercised (playback never
/// starts), so this render exercises the chrome layout alone.
extension PlayerViewModel {
    @MainActor
    public static func previewPlaying() -> PlayerViewModel {
        let vm = PlayerViewModel(
            deviceProfileBuilder: DeviceProfileBuilder(probe: PreviewCapabilityProbe()),
            clock: ContinuousClock(),
            server: nil,
            engineFactory: { fatalError("preview VM never starts playback") },
            audioSession: PreviewAudioSession(),
            nowPlaying: PreviewNowPlaying(),
            subtitleFetch: { _ in .rejected },
            fileResumeStore: FileResumeStore(defaults: .standard, now: Date.init),
            openLog: Log.retained(category: "PlayerOpen")
        )
        vm.itemTitle = "The Grand Budapest Hotel"
        vm.surface = .playing
        vm.isPlaying = true
        vm.desiredPlaying = true   // the transport glyph reads intent, so the preview must set it
        vm.currentDuration = CMTime(seconds: 5_460, preferredTimescale: 600)   // 1:31:00
        vm.currentPosition = CMTime(seconds: 1_920, preferredTimescale: 600)   // 0:32:00
        let audio = AudioTrack(id: .jellyfinStream(1), displayName: "English",
                               languageCode: "eng", detailLabel: "TrueHD · 7.1")
        vm.availableAudioTracks = [audio]
        vm.selectedAudioTrack = audio
        let subtitle = SubtitleTrack(id: .jellyfinStream(2), displayName: "English",
                                     languageCode: "eng", isForced: false,
                                     detailLabel: "SRT · External", isExternal: true)
        vm.availableSubtitleTracks = [subtitle]
        vm.selectedSubtitleTrack = subtitle
        // A chaptered movie so the HUD previews render the full chip set (audio +
        // subtitles + speed + chapters) — the input the icon-only overflow fallback needs.
        // `playingItem` is the only source of `chapters` (a computed pass-through); the
        // display title still comes from `itemTitle` above, so this doesn't disturb it.
        let movie = Movie(
            id: ItemID(rawValue: "preview-movie"),
            title: "The Grand Budapest Hotel", overview: nil, year: 2014,
            runtime: .seconds(5_460), communityRating: nil, officialRating: nil, genres: [],
            primaryTag: nil, backdropTags: [], logoTag: nil, thumbTag: nil,
            userData: UserItemData(played: false, playbackPositionTicks: 0, playCount: 0, isFavorite: false)
        )
        vm.playingItem = .movie(MovieDetail(
            movie: movie, tagline: nil, studios: [], directors: [], people: [],
            chapters: [
                Chapter(index: 0, name: "Opening", start: .seconds(0)),
                Chapter(index: 1, name: "The Lobby", start: .seconds(900)),
                Chapter(index: 2, name: "Finale", start: .seconds(5_400))
            ]
        ))
        return vm
    }
}

private struct PreviewAudioSession: AudioSessionControlling {
    func activate() async throws {}
    func deactivate() async {}
}

private struct PreviewCapabilityProbe: CapabilityProbe {
    func hdrSupport() -> HDRSupport { .none }
    func avPlayerSupport() -> AVPlayerSupport {
        AVPlayerSupport(containers: [.mp4, .mov, .hls], videoCodecs: [.h264, .hevc], audioCodecs: [.aac, .ac3, .eac3])
    }
}

private final class PreviewNowPlaying: NowPlayingUpdating {
    func configure(
        onSeek: @escaping @MainActor (CMTime) -> Void,
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void,
        onToggle: @escaping @MainActor () -> Void
    ) {}
    func update(position: CMTime, duration: CMTime, rate: Double, defaultRate: Double, title: String) {}
    func clear() {}
}
#endif
