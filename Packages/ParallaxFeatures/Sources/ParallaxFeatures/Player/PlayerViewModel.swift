import Foundation
import Observation
import CoreMedia
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

/// The active SMB/local session's resume-tracking state — see `PlayerViewModel.fileSession`.
/// Existence ⟺ there's a live SMB session with an id (non-optional `itemID`); Jellyfin
/// sessions leave it nil. Cleared as ONE value via `clearSMBSession()`.
struct FileSessionState {
    /// The `FileResumeStore` key progress beats persist under. Set from
    /// `FilePlaybackItem.resumeKey` in `start(fileItem:)`.
    var resumeKey: FileResumeKey
    /// When a resume position was last persisted, on `PlayerViewModel.elapsed` — throttles the
    /// `.playing`/`.paused` beat writes to one per ~10s, mirroring the Jellyfin progress-report
    /// cadence. Nil until the first write, which always goes out.
    var lastResumeWrite: Duration?
    /// The newest throttled save spawned by `saveSMBResumeThrottled`. Each save awaits the one
    /// before it, so saves land in spawn order and an older position never overwrites a newer
    /// one. A stale save must not outrun the terminal write: the teardown awaits the chain (via
    /// `clearSMBSession()`) before it, so a delayed beat can never land on the store actor AFTER
    /// the terminal write and resurrect a resume.
    var resumeSaveTask: Task<Void, Never>?
    /// `FilePlaybackItem.keepResumeFrame`, run when the session ends stopped partway.
    let keepResumeFrame: @Sendable (Double) async -> Void
    /// The film played to its end, so the teardown marks it finished instead of saving where it
    /// stopped.
    var playedToEnd = false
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
    enum Surface {
        case idle
        case loading(Cover)
        case playing
        case failed(AppError)
    }

    /// What `.loading` is covering.
    enum Cover {
        /// Nothing of this item is on screen yet: a first play or an episode handoff.
        case cold
        /// An engine-reusing reload over a live frame, and the intent it honors. It ends where
        /// the phase leaves `.loading` — on the NEW session's first live beat, several hundred
        /// ms after the drain returned — so it spans the reload's TAIL too. Ending it with the
        /// drain instead is what used to unmount the chip row and fold a live scrub for that
        /// tail, and spent the last stretch of every scrub claiming an audio switch.
        ///
        /// `picture` is whether this item's picture was up when the reload began: one picked
        /// before the film first played reloads under a picture nobody has seen.
        case reload(PendingReload, picture: Bool)
    }

    /// `didSet` rather than a line at each of the ten `.failed` sites: a failed session
    /// publishes no further position beat, so a seek hold left standing has nothing left that
    /// could ever hand the bar back — it would ride under the error scrim and into the retry as
    /// a resume point nothing played. Every route into `.failed` owes that, and a rule the
    /// property enforces cannot be forgotten by the next one.
    var surface: Surface = .idle {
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
    func coverLoading() {
        if case .loading = surface { return }
        surface = .loading(.cold)
    }
    /// The engine this session is driving, nil before the first `loadAndPlay` and after
    /// `stop()`. Read-only here: `engineSlot` owns the lifetime. A view reading this reads
    /// `EngineSlot.current`, so it observes the slot.
    public var engine: (any PlaybackEngine)? { engineSlot.current }

    let engineSlot = EngineSlot()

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
    var surfaceFrozen = false
    func freezeVideoSurface() {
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
    func unfreezeVideoSurface() {
        guard !isExiting, surfaceFrozen else { return }
        surfaceFrozen = false
        unfreezeSurfaceAction?()
    }
    public internal(set) var availableAudioTracks: [AudioTrack] = []
    public internal(set) var availableSubtitleTracks: [SubtitleTrack] = []
    public internal(set) var selectedAudioTrack: AudioTrack? = nil
    public internal(set) var selectedSubtitleTrack: SubtitleTrack? = nil
    /// The subtitle the app draws itself: its renderer, what it was loaded with, and the fetch
    /// behind it.
    let subtitleDisplay: SubtitleDisplay
    public var subtitleRenderer: SubtitleRenderer? { subtitleDisplay.renderer }
    public var sidecarSubtitleInfo: SidecarSubtitleInfo? { subtitleDisplay.shownInfo }
    /// Where each subtitle the app draws is fetched from, by the stream index in its row's id.
    /// Jellyfin fills it from `resolved.subtitleStreamURLs`; SMB from the sidecar files found
    /// beside the video.
    var subtitleURLs: [Int: URL] = [:]
    /// The line streams of the text subtitles stored in the played file, by stream.
    var fileSubtitles: [Int: FileSubtitle] = [:]
    /// What was on screen when the selected subtitle of the file's own was picked. Such a pick
    /// lands at once, before any of its lines is read, so this is what a failure goes back to.
    var subtitleBeforeFileSubtitle: SubtitleTrack?
    func subtitleDocument(for track: SubtitleTrack?) -> SubtitleDocument? {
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
    public internal(set) var subtitleFetchFailureTick = 0
    @ObservationIgnored var announcementListeners: [UUID: AsyncStream<String>.Continuation] = [:]
    /// The subtitle on screen: the last one that LANDED (a drawn sidecar, an engine track, a
    /// burn-in, or Off), never an optimistic pick. A sidecar that doesn't land hands the selection
    /// back to it, once (`sidecarFailed`).
    var landedSubtitle: SubtitleTrack?
    /// The user's pick on its way to the screen. Its language is remembered when it lands; a pick
    /// that doesn't land (a failed load, a newer pick, the session's end) never reaches the server.
    var pendingSubtitlePick: SubtitlePick?
    struct SubtitlePick { let track: SubtitleTrack? }
    public internal(set) var currentPosition: CMTime = .zero {
        didSet {
            succession.updatePosition(seconds: CMTimeGetSeconds(currentPosition))
            recomputeCurrentChapterID()
            segmentPromptGate.playheadMoved(toSegment: segmentUnderPlayhead?.id)
        }
    }
    public internal(set) var currentDuration: CMTime = .zero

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
    var bufferedTo: CMTime?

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
    var emptyStretches: [EmptyStretch] = []
    var emptyStretchWatch: Task<Void, Never>?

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

    func fraction(of time: CMTime) -> Double {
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
    public internal(set) var isPlaying: Bool = false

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
    public internal(set) var desiredPlaying: Bool = false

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

    /// The line under the title that says what the episode belongs to: "Severance · Season 1".
    /// Nil for movies and share files, which the title names in full. In two parts so a long
    /// series name gives way before the season does.
    public var titleContext: TitleContext? {
        guard let seriesName, !seriesName.isEmpty else { return nil }
        return TitleContext(series: seriesName, seasonSuffix: seasonNumber.map { " · Season \($0)" })
    }

    public nonisolated struct TitleContext: Equatable, Sendable {
        public let series: String
        public let seasonSuffix: String?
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
    let stall: StallDebounce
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
            case .audio: "Audio"
            case .subtitle: "Subtitles"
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
        public var title: String { "Couldn’t Switch \(requested.kindLabel)" }

        /// What happened and what kept playing. Off has no source of its own to blame, so
        /// turning subtitles off is phrased as the user's intent. A subtitle switch with nothing
        /// to fall back to left subtitles off, which is what it says.
        public var message: String {
            if case .subtitle(nil) = requested {
                let kept = fallback.map(\.displayName) ?? "the previous track"
                return "Couldn’t turn subtitles off. Playback kept \(kept). Nothing was lost."
            }
            let stayed = switch (requested, fallback) {
            case (_, let fallback?): "Playback stayed on \(fallback.displayName)"
            case (.subtitle, nil): "Subtitles stayed off"
            case (.audio, nil): "Playback continues on the previous track"
            }
            return "The \(requested.displayName) source didn’t respond. \(stayed). Nothing was lost."
        }
    }
    public internal(set) var trackSwitchFailure: TrackSwitchFailure?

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
    public internal(set) var playbackRate: Float = 1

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
    var activeSession: LiveSession?

    struct LiveSession {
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
    let diagnostics: SessionDiagnostics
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
    func showOnLockScreen(position: CMTime, duration: CMTime, playing: Bool) {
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
    var transcodeCopiedAudio: Set<String> = []
    var transcodeChannelsHeard: [Int: Int] = [:]

    /// The chapters of the file a file session plays: the ones its delivery read, else the ones
    /// the engine reads from a chapter track.
    var fileChapters: [Chapter] = [] {
        didSet {
            recomputeChapterFractions()
            recomputeCurrentChapterID()
        }
    }

    /// The picture of the file a file session plays, as its delivery read it.
    var filePicture: PictureShape?

    /// Chapter start fractions (0...1) of the current duration — the progress bars'
    /// tick positions on every platform. Empty until the duration is known.
    /// Cached, not computed-per-read: the scrubber body re-evaluates ~2 Hz off the
    /// periodic time observer, and this maps every
    /// chapter through a divide. Recomputed only when the chapter set (`playingItem`) or
    /// the duration actually changes — see `recomputeChapterFractions` / `applyDuration`.
    public internal(set) var chapterFractions: [Double] = []

    func recomputeChapterFractions() {
        let dur = CMTimeGetSeconds(currentDuration)
        guard dur > 0 else { chapterFractions = []; return }
        chapterFractions = chapters.map { ($0.start.fractionalSeconds / dur).unitClamped }
    }

    /// Sets `currentDuration` and refreshes the derived `chapterFractions` ONLY when the
    /// value actually changes. The duration lands once per asset and then repeats
    /// unchanged on every position beat (~2/s), so gating the recompute on a real change
    /// is what keeps this off the per-beat path. Every duration write goes through here.
    func applyDuration(_ duration: CMTime) {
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

    /// The id of the chapter the bar's virtual indicator sits in, stored so `PlayerShelf` observes
    /// only discrete chapter transitions instead of every playback clock tick.
    public private(set) var currentChapterID: Int?

    private func recomputeCurrentChapterID() {
        currentChapterID = Self.chapter(in: chapters, atSeconds: CMTimeGetSeconds(virtualPosition))?.id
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
    var isHoldingStillFrame = false
    /// Counts `beginScrubHold` calls, including one that finds the hold already up: the newest
    /// gesture owns the hold, and a commit made under an older one leaves it alone.
    var scrubHoldOwner: UInt64 = 0

    /// False while the player is still arriving on screen. A stream that is ready sooner stays
    /// paused under the loading cover: started then, the picture would run on a surface that is
    /// still moving.
    var presentationHasSettled = false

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
    var engineShouldPlay: Bool { desiredPlaying && !isHoldingStillFrame && presentationHasSettled }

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
    func commandTransport(_ playing: Bool) {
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

    let deviceProfileBuilder: DeviceProfileBuilder
    /// Every timer the player runs: the stall debounce, the keepalive, the delivery probe, the
    /// reload's resolve deadline, the seek-hold watchdog and the SMB resume throttle.
    let clock: any Clock<Duration>
    /// `clock` read as time since this view model was built.
    let elapsed: @Sendable () -> Duration
    /// Folds a burst of ±10s seek taps (iOS double-tap) or clicks (tvOS) into one seek.
    let seekCommits: SeekCommitCoalescer
    /// The Jellyfin play session's reports, encode kill and keepalive. See `SessionReporter`.
    let reporter: SessionReporter
    /// The server the session streams from; nil for a file, which reports to no one.
    let server: JellyfinPlayback?
    let engineFactory: @MainActor @Sendable () -> any PlaybackEngine
    let audioSession: AudioSessionLease
    /// The local resume store SMB progress beats persist into. Injectable so tests read/write
    /// an isolated suite-backed store instead of `UserDefaults.standard`.
    let fileResumeStore: FileResumeStore
    /// The languages each video opens on, which a switch made here may change.
    let trackPreferences: TrackPreferences
    var stateTask: Task<Void, Never>?
    /// The in-flight play/pause command — retargeted on every toggle so a tap
    /// burst coalesces to the last intent (see `togglePlayPause`).
    var transportTask: Task<Void, Never>?
    var resolved: ResolvedPlayback?
    /// The SMB path's subtitle rows the app draws itself: the text streams stored in the file,
    /// then the files beside it. `resolved` is nil there, so the Jellyfin machinery cannot build
    /// them. Set in `start(fileItem:)` and appended to the engine's inventory on every `.ready`
    /// beat, which would otherwise replace them.
    var subtitleFileTracks: [SubtitleTrack] = []
    /// Server subtitle stream index → the id of the published menu row that renders it.
    /// Written with the menu in the `.ready` inventory beat; the only reader is the
    /// server-preferred default, which is expressed in STREAM indices while the rows are
    /// keyed by renderer. Empty on SMB/local and on the transcode path.
    var subtitleRowIDsByStream: [Int: TrackID] = [:]
    /// The player was closed (`beginExit()`). Terminal: nothing reopens it, so a replay whose
    /// teardown the close landed in never starts its next item.
    var isClosed = false
    /// The session's end, once begun: its teardown, running or done, which every `stop()` joins,
    /// and whether that teardown has drained the engines and deactivated audio yet.
    /// `resetForReplay` clears it for the fresh session.
    struct SessionEnd {
        let teardown: Task<Void, Never>
        var releasedAudio = false
    }
    var sessionEnd: SessionEnd?
    /// The replay in flight (`retry()`, an episode handoff), which `close()` cancels and joins.
    var replaying: Task<Void, Never>?
    /// The switch to another video in flight, and the one chosen after it while it was opening.
    var switching: PlaybackStart?
    var queuedSwitch: PlaybackStart?
    @ObservationIgnored let shareFolder: ShareFolder?
    /// The share film playing, or opening. Nil on every Jellyfin session.
    var playingVideo: Item?
    /// The share list as it stood when the playing film started.
    @ObservationIgnored var videosAtStart: [Item] = []
    /// The Episodes shelf: the playing series' seasons, the one shown, and the episodes of each
    /// season asked for.
    public internal(set) var seasonShelf: PlayerSeasonShelf?
    @ObservationIgnored var seasonsLoadTask: Task<Void, Never>?
    @ObservationIgnored var seasonLoadTasks: [ItemID: Task<Void, Never>] = [:]
    @ObservationIgnored var seasonLoadGeneration: [ItemID: UInt64] = [:]
    /// The exit fence: the in-flight start path bails at its next checkpoint instead of
    /// resurrecting playback after dismissal or across a replay's teardown.
    var isExiting: Bool { isClosed || sessionEnd != nil }
    /// The newest start this view model has begun: the session generation it starts into, and
    /// whether its cold start is still executing. A replay can begin a start while the one it
    /// superseded is still suspended in its resolve, so every unwind a start owes — ending its
    /// audio, dropping the cold-start latch, raising its failure — is owed only while it is still
    /// the newest. Later than that it would land on the session that replaced it.
    struct StartAttempt {
        let generation: Int
        var isCold: Bool
    }
    var newestStart: StartAttempt?
    /// A cold start is executing. The HUD is live during loading, so a track pick could otherwise
    /// land in the sliver where `beginPlayback` is suspended (engine.load) and race it with a
    /// second resolve/engine.
    var isStartingPlayback: Bool { newestStart?.isCold == true }

    /// Records a start into `generation`, which every entry reads before its first await: read
    /// after it, the generation would be that of whatever replaced the start.
    func claimStart(_ generation: Int, cold: Bool) {
        newestStart = StartAttempt(generation: generation, isCold: cold)
    }

    /// No newer start has begun since the one into `generation`.
    func isNewestStart(_ generation: Int) -> Bool { newestStart?.generation == generation }

    /// A start's failure reaches the surface only while its session is the one on screen. Once a
    /// teardown is running, a replay or the exit owns what the surface shows next.
    func failStart(_ error: AppError, generation: Int) {
        guard isNewestStart(generation), sessionEnd == nil else { return }
        surface = .failed(error)
    }

    func endColdStart(_ generation: Int) {
        if isNewestStart(generation) { newestStart?.isCold = false }
    }
    /// The language settings were applied to this item's initial tracks —
    /// once per `start`, never on track-switch reloads or duplicate `.ready` beats.
    var didApplyPreferredTracks = false
    /// The user picked a subtitle, or Off, on this item, so the settings no longer choose it.
    var didPickSubtitle = false
    /// The intent `phase == .loading` is covering, when an engine-reusing reload put it there
    /// rather than a cold start (see `Cover.reload`). Drives the loader caption, the scrim's
    /// flavour and `acceptsPlaybackCommands`.
    var midSessionReload: PendingReload? {
        guard case .loading(.reload(let intent, _)) = surface else { return nil }
        return intent
    }
    public var isMidSessionReload: Bool { midSessionReload != nil }
    /// A reload is actually in flight, so input must merge into `pendingReload` instead of
    /// reaching an engine that is being swapped out from under it. Strictly narrower than
    /// `isMidSessionReload`: acceptance spans the tail, queueing must not — a seek arriving
    /// after the drain ended would merge with nothing left to spend it.
    var isReloadingTranscode: Bool { reloadInFlight != nil }
    var lastPosition: CMTime = .zero
    /// A scrub/seek commit in flight: `currentPosition` reads the committed target (or the
    /// engine's own forward projection off it), not the engine's stale clock, until the engine
    /// reports an OBSERVED one. See `SeekHold` and `publish(position:provenance:)`. Nil
    /// whenever no seek is outstanding.
    ///
    /// Read off the flight, which carries it (`SeekFlight.hold`): a committed or landing flight
    /// is one, and a preview may sit over one.
    var seekHold: SeekHold? { flight?.hold }

    /// The standing hold's silence budget — see `SeekHold.watchdog`. Nil whenever no hold
    /// stands. Armed by `commitSeek`, restarted by every beat in `handle(_:from:)`, and retired
    /// by `flight`'s `didSet` on every write that leaves no hold standing, which only the
    /// arming site would otherwise remember to do.
    var seekHoldWatchdogTask: Task<Void, Never>?

    /// The one seek in flight — gesture, commit and landing — or nil when the bar is settled.
    /// See `SeekFlight`. Every transition is a method below; nothing else writes it.
    public internal(set) var flight: SeekFlight? {
        didSet {
            recomputeCurrentChapterID()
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
    var seekInEngine: CMTime?
    /// Monotonic flight ids. Never reset: identity has to survive a reload, a track switch
    /// and a `retry()` within one view model, or the bar could key an animation on a number it
    /// has already used.
    var lastFlightID: UInt64 = 0
    let nowPlaying: any NowPlayingUpdating
    var itemTitle: String = ""
    /// HUD-only episode number prepended to `title` (e.g. `"2. <name>"`); nil for
    /// movies and SMB. Reset on every `start*` so an episode→movie swap clears it.
    var episodeNumber: Int?
    var seriesName: String?
    var seasonNumber: Int?

    // Transcode track switching: the server bakes one audio + only text subs
    // into a transcode, so switching tracks means re-resolving the stream around
    // a different source index. We keep the item + the current indices to rebuild.
    var playingItem: ItemDetail? {
        didSet { recomputeCurrentChapterID() }
    }

    /// The playing item's artwork hue, once it has been derived — the colour the scrub bar
    /// paints its provisional elements in (see `PlayerViewModel.scrubAccent`). Nil means the bar
    /// stays its monochrome white, which is the pre-accent look.
    public var accentHSB: AccentHSB? { accent.hsb }
    let accent: PlayerAccent

    /// The scene preview card above the scrub playhead during a continuous drag or swipe.
    /// Nil outside continuous scrubs and when the playing item has no preview source.
    public var scrubPreview: ScrubPreview? {
        isPreviewBubbleActive ? scrubPreviews.current : nil
    }
    /// Whether the floating preview bubble (timestamp, chapter, and optional thumbnail card) is
    /// live for the current scrub gesture. Flips off synchronously on `endScrubPreview()` /
    /// `cancelPreview()` / `commitSeek` so the timestamp and thumbnail always dismiss together
    /// even on items without trickplay.
    public internal(set) var isPreviewBubbleActive = false
    /// Physical pixel height of the scrub preview card, used to pick an appropriate Jellyfin
    /// trickplay resolution using the item's actual aspect ratio. Defaults to Apple TV's 180 pt × 2x.
    public var previewTargetPixelHeight: Int = 360
    let scrubPreviews = ScrubPreviewLoader()

    /// How the playing video was asked for, as far as its start got: an id until its detail
    /// arrives, then the detail, so Try Again asks again without fetching what it already has.
    enum PlaybackStart {
        case itemID(ItemID, fromBeginning: Bool)
        case item(ItemDetail, fromBeginning: Bool)
        case file(Item)
    }
    /// The current session's start, which `retry()` replays, "Play from Beginning" included.
    var currentStart: PlaybackStart?
    /// Stops the SMB delivery and releases its reader when the current session ends (nil on
    /// every Jellyfin session). An orphaned delivery holds an SMB connection and a
    /// LAN-reachable file URL, so it must die with the session: `tearDownSMBBridge()` runs
    /// and clears it.
    var fileCleanup: (@Sendable () async -> Void)?
    /// What the current file's delivery says of itself, for the debug panel. Nil on every
    /// Jellyfin session.
    var fileDelivery: (facts: DeliveryFacts?, activity: @Sendable () async -> BridgeActivity?)?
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
    var fileSession: FileSessionState?
    var currentAudioStreamIndex: Int?
    var currentSubtitleStreamIndex: Int?

    /// What the NEXT engine-reusing reload must honor: a seek target, an audio pick, a
    /// subtitle pick, in any combination (see `PendingReload`). Every action taken during a
    /// reload merges here; `drainPendingReloads` spends it, one reload per standing intent.
    var pendingReload = PendingReload()
    /// The intent the in-flight reload is honoring; nil when no reload runs. Also the
    /// drain's single-flight latch — a second caller sees it and leaves the running loop to
    /// pick up whatever it just merged.
    var reloadInFlight: PendingReload?
    /// Bumped by `stop()`, so everything that suspends inside one session can tell that the
    /// session it belongs to is over. `isExiting` cannot answer that: `resetForReplay`
    /// (retry, and the auto-advance episode handoff) disarms the fence again for the fresh
    /// start, and a reload parked across that window would otherwise wake up and write the
    /// previous item's stream, picks and sidecar into the session that replaced it.
    var sessionGeneration = 0

    /// Deadline for the re-resolve inside an engine-reusing reload (a track switch). That
    /// span shows the loading scrim with NO watchdog armed yet —
    /// the engine's load and stall deadlines only arm from `engine.play()` — so an unbounded
    /// resolve left the scrim up forever (tvOS field report, 2026-07-20).
    static let reloadResolveDeadline: Duration = .seconds(15)

    /// Pre-warms a resumed or reloaded Jellyfin HLS stream at the target offset before AVPlayer
    /// asks for the fMP4 init segment.
    @ObservationIgnored let warmTranscode: @Sendable (URL, Double) async -> Void
    @ObservationIgnored let httpUserAgent: String?
    @ObservationIgnored var transcodeWarmTask: Task<Void, Never>?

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
        trackPreferences: TrackPreferences,
        shareFolder: ShareFolder? = nil,
        openLog: DiagnosticsChannel
    ) {
        self.shareFolder = shareFolder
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
        self.trackPreferences = trackPreferences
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

    isolated deinit {
        // Match the JellyfinSearchViewModel teardown discipline: the consumer
        // Task is stored on the VM, so cancel it on the MainActor before
        // release. The engine's stream finishes on teardown() (called from
        // stop()); cancelling here makes teardown immediate if stop() was
        // never reached.
        stateTask?.cancel()
        seekHoldWatchdogTask?.cancel()
        transcodeWarmTask?.cancel()
        seasonsLoadTask?.cancel()
        seasonLoadTasks.values.forEach { $0.cancel() }
    }

    // MARK: - Skip segments & episode succession

    /// The playing item's skip segments and neighbors. See `EpisodeSuccession`.
    let succession: EpisodeSuccession
    /// Previous/next episode in airing order (`.none` for movies and at the
    /// series' first/last episode). Source for the prev/next buttons + autoplay.
    var adjacentEpisodes: AdjacentEpisodes { succession.adjacentEpisodes }
    public var nextEpisode: Episode? {
        if case .episode(let episode) = nextInList { episode } else { nil }
    }
    public var previousEpisode: Episode? {
        if case .episode(let episode) = previousInList { episode } else { nil }
    }
    /// Whether the prev/next transport shows: for an episode, and for a share film whose folder
    /// held other videos when the player opened. Stable for the session, so a focused button
    /// never unmounts mid-press on tvOS.
    public var supportsListNavigation: Bool {
        succession.supportsEpisodeNavigation || shareFolder?.hadNeighbours == true
    }

    // MARK: - The list around the playing video

    /// A video the player can switch to: an episode of the playing series, or a film in the
    /// playing film's share folder.
    public nonisolated enum PlaylistEntry: Hashable, Sendable {
        case episode(Episode)
        case video(Item)

        public var id: ItemID {
            switch self {
            case .episode(let episode): episode.id
            case .video(let video): video.id
            }
        }
    }

    /// Where a share film plays from: the videos of the folder it was picked in, in that folder's
    /// order, and how to open any of them.
    struct ShareFolder {
        /// The folder's videos as last listed. Empty for a film played without its folder.
        let videos: @MainActor () -> [Item]
        let open: @MainActor (Item) async throws -> FilePlaybackItem
        /// The folder held more than the one video when the player opened.
        let hadNeighbours: Bool
        /// Lists the folder again in the background; the new listing reaches `videos`.
        let relist: @MainActor () -> Void
        /// A video's tile, as the folder's grid shows it.
        let tile: @MainActor (Item) async -> FileTile
    }

    /// The share list: the folder's videos as last listed, with the playing film kept in the place
    /// it had when it started if its file has since left the folder.
    var listedVideos: [Item] {
        let listed = shareFolder?.videos() ?? []
        guard let playingVideo else { return listed }
        return listed.keeping(playingVideo, placedAsIn: videosAtStart)
    }

    public var previousInList: PlaylistEntry? { neighbours.previous }
    public var nextInList: PlaylistEntry? { neighbours.next }

    private var neighbours: (previous: PlaylistEntry?, next: PlaylistEntry?) {
        guard shareFolder != nil else {
            return (adjacentEpisodes.previous.map(PlaylistEntry.episode), adjacentEpisodes.next.map(PlaylistEntry.episode))
        }
        guard let playingVideo else { return (nil, nil) }
        return listedVideos.map(PlaylistEntry.video).neighbours(of: playingVideo.id)
    }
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
    var segmentUnderPlayhead: MediaSegment? {
        succession.currentSegment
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
    @ObservationIgnored public internal(set) lazy var segmentPromptGate = SegmentPromptGate(clock: clock) { [weak self] in self?.activeSegmentID }
}
