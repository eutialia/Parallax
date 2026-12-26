import Foundation
import AVFoundation
import CoreMedia
import ParallaxCore

@MainActor
public final class AVKitEngine: NSObject, PlaybackEngine, AVPlayerHosting {
    public nonisolated let state: AsyncStream<PlaybackBeat>
    private nonisolated let continuation: AsyncStream<PlaybackBeat>.Continuation

    /// The session `load()` last opened, and whether it is still publishing. See `SessionPhase`.
    private var phase: SessionPhase = .live(.none)
    private var session: PlaybackSessionID { phase.id }

    private func isLive(_ session: PlaybackSessionID) -> Bool { phase == .live(session) }

    private let player = AVPlayer()
    public nonisolated var avPlayer: AVPlayer { player }

    /// Injected buffering profile — see `StartupTuning`. `.systemDefault` (every field
    /// `nil`) applies nothing unless the loaded asset specifies `preferredStartupBufferSeconds`.
    private let tuning: StartupTuning

    private let prepareDisplay: (@MainActor (AVAsset, PlayableAsset.DisplayCriteriaHint?) async -> Void)?
    private var displayPrepared = false
    /// Whether the current item received a startup forward-buffer cap (from the asset or
    /// `tuning`) that `releaseStartupTuning` should hand back to AVFoundation once playing.
    private var appliedStartupBufferCap = false
    /// Whether `play()` has been called for the current item. When an item reaches `.readyToPlay`
    /// before `play()` (e.g. while an iOS presentation slide-up is settling), the engine primes
    /// the decoder via `preroll(atRate:)` while keeping the playhead frozen at rate 0.
    private var hasRequestedPlay = false

    /// Live playback clock for the client-side subtitle overlay.
    public nonisolated var currentTime: CMTime { player.currentTime() }

    /// The item the player is playing right now.
    private var currentItem: AVPlayerItem?
    /// The user-selected playback speed. Stored so `play()` (which resumes at
    /// `defaultRate`) honors it, and so a mid-playback change applies immediately.
    private var desiredRate: Float = 1
    private var statusObservation: NSKeyValueObservation?
    /// Player-level (survives reloads — installed once in `init`): flips of
    /// `timeControlStatus` drive the `.buffering` beats. The periodic time
    /// observer can go quiet while playback is stalled (time isn't advancing),
    /// so a stall must be reported edge-triggered, not poll-discovered.
    private var timeControlObservation: NSKeyValueObservation?
    private var timeObserverToken: Any?
    private var boundaryObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    /// Surfaces a `.failed` if the item never becomes playable within the deadline — `load()` never
    /// throws here (every AVFoundation setter is non-throwing), so without this a dead URL / stuck
    /// segment fetch would strand the player on the loading scrim forever. Armed in `play()`,
    /// disarmed by the first beat / `.ready` / terminal state / detach.
    private let loadWatchdog: Watchdog
    /// The diagnostics file, for what a device must keep of a failure: every field that logs
    /// `.public`. CoreMedia's comments and the URL stay in Console, where they can be private.
    private let failureLog: DiagnosticsChannel
    /// Bounds a mid-playback stall: a network death after the first frame parks the player in
    /// `.waitingToPlayAtSpecifiedRate` (→ `.buffering`) retrying a dead socket with no AVFoundation
    /// timeout — the SMB bridge makes this eternal (it silently resets TCP on NAS loss and AVPlayer
    /// retries the live listener forever). Armed on entering `.waitingToPlayAtSpecifiedRate`,
    /// disarmed by any playing or paused beat / terminal state / detach; expiry yields
    /// `.failed(.networkStalled)`. A tick during the wait leaves it running, and a seek starts it over.
    private let stallWatchdog: Watchdog
    /// Bounds an out-of-buffer `seek(to:)`. A paused player fetches the target's segment without
    /// entering `.waitingToPlayAtSpecifiedRate`, so `stallWatchdog` never arms, and the seek stays
    /// pending for as long as the segment does not arrive: on a dead link, for good. Armed with
    /// the fetch's `.buffering` echo, disarmed when the newest seek returns and with
    /// `stallWatchdog` at every terminal state (`disarmStallDeadlines`). Its own instance
    /// because the paused beats that land while the seek waits disarm `stallWatchdog`.
    private let seekFetchWatchdog: Watchdog

    /// Longer than the thumbnailer's 20 s decode budget: a cold transcode or seek can take longer
    /// to its first frame than a single snapshot.
    private static let loadDeadline: Duration = .seconds(30)
    /// Longer than the load's: a LAN or NAS hiccup or a Jellyfin transcode catching up can pause
    /// frames for tens of seconds and recover on its own, and a false failure mid-film costs more
    /// than one at load.
    private static let stallDeadline: Duration = .seconds(45)

    /// Both stall deadlines end with the item: a failure, the end, a reload or a teardown. A
    /// deadline left running would fail the session again later and replace its real error.
    private func disarmStallDeadlines() {
        stallWatchdog.disarm()
        seekFetchWatchdog.disarm()
    }

    private func armStallWatchdog(for session: PlaybackSessionID) {
        stallWatchdog.armIfIdle { [weak self] in self?.handleStallTimeout(from: session) }
    }

    /// Loads the media-selection inventory off the actor. Held so `teardown()`
    /// can cancel it — otherwise a slow `loadMediaSelectionGroup` keeps the
    /// AVPlayerItem (and its open network connection) alive after dismissal.
    private var inventoryTask: Task<Void, Never>?

    /// The asset declared that the app draws every subtitle itself
    /// (`PlayableAsset.engineSubtitlesDisabled`), so AVFoundation must never render a
    /// legible option. AVPlayer has no switch that disables subtitle rendering, so enforcement is a
    /// deselect at each point AVFoundation re-applies its automatic selection criteria —
    /// when the media selection groups load, on `.ready`, and after any audible selection
    /// (documented: criteria re-apply on a selection in another group) — plus
    /// `setSubtitleTrack` refusing to select for the lifetime of the asset. Set on each
    /// `load()`.
    private var engineSubtitlesDisabled = false
    /// The `load()`-time deselect, held so `teardown()`/a reload can cancel it —
    /// same rationale as `inventoryTask`.
    private var subtitleDeselectTask: Task<Void, Never>?

    private var seeks = SeekWindows()
    private var clockProvenance: PositionProvenance { seeks.provenance }

    // Server-side track metadata for the current asset, used to label tracks a
    // transcode manifest left unnamed.
    private var mediaStreams: [MediaStreamInfo] = []
    private var defaultAudioStreamIndex: Int?
    private var defaultSubtitleStreamIndex: Int?
    private var listsChapterTrack = false

    /// - Parameter prepareDisplay: Asks the display for the asset's native mode and waits out
    ///   the switch. It runs before the item reaches the player: AVPlayer that is choosing a
    ///   variant while HDMI re-negotiates finds none the display takes and fails the item
    ///   (`AVErrorNoCompatibleAlternatesForExternalDisplay`, seen on an Apple TV switching
    ///   frame rate). It runs on an engine's first load only, because an engine is reused
    ///   only by a track switch, which delivers the same video.
    /// - Parameter clock: Times the load and stall deadlines.
    /// - Parameter failureLog: Keeps what a failure or an expired deadline leaves behind.
    public init(
        tuning: StartupTuning = .systemDefault,
        clock: any Clock<Duration>,
        failureLog: DiagnosticsChannel = Log.retained(category: "Player"),
        prepareDisplay: (@MainActor (AVAsset, PlayableAsset.DisplayCriteriaHint?) async -> Void)? = nil
    ) {
        self.tuning = tuning
        self.failureLog = failureLog
        self.prepareDisplay = prepareDisplay
        loadWatchdog = Watchdog(deadline: Self.loadDeadline, clock: clock)
        stallWatchdog = Watchdog(deadline: Self.stallDeadline, clock: clock)
        seekFetchWatchdog = Watchdog(deadline: Self.stallDeadline, clock: clock)
        let (stream, continuation) = PlaybackStateStream.makeStream()
        self.state = stream
        self.continuation = continuation
        super.init()
        // Unlike the item-status KVO (delivered on the main run loop), AVPlayer
        // flips timeControlStatus from its own internal queue — hop to main
        // instead of assuming isolation.
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handleTimeControlChange() }
            }
        }
    }

    /// The ONE way a beat leaves this engine. A callback publishes with the session it was
    /// INSTALLED for, so a KVO block, a notification, a periodic tick, an inventory load or an
    /// armed watchdog left over from media a reload replaced yields into the void instead of
    /// onto the live session's stream. Every ad-hoc staleness test this engine used to carry
    /// (`item === currentItem`, `Task.isCancelled` on the inventory, `currentItem != nil` in
    /// the watchdogs, and nothing at all on the periodic observer) collapses into this.
    ///
    /// It is also the one place a session ends, so every terminal path ends it the same way:
    /// the item's own failure, its end, and both watchdog expiries. The item outlives the
    /// session, so ending it also pauses the player and ends its deadlines. See `SessionPhase`.
    private func yield(_ state: PlaybackState, from session: PlaybackSessionID) {
        guard let next = phase.publishing(state, from: session) else { return }
        let ending = next != phase
        phase = next
        continuation.yield(PlaybackBeat(session: session, state: state))
        guard ending else { return }
        player.pause()
        loadWatchdog.disarm()
        disarmStallDeadlines()
    }

    /// Emits the beat matching the player's transport state the moment it flips:
    /// `.waitingToPlayAtSpecifiedRate` → `.buffering` (mid-stream stall — a seek
    /// past the buffer or a network underrun), `.playing` → `.playing` (snappy
    /// stall-clear instead of waiting for the next periodic tick). `.paused` is
    /// owned by `pause()` and the periodic observer.
    private func handleTimeControlChange() {
        guard case .live(let session) = phase,
              let item = currentItem, item.status == .readyToPlay else { return }
        loadWatchdog.disarm()   // transport is responding — the load is alive
        let position = player.currentTime()
        let buffered = Self.bufferedEnd(of: item, at: position)
        switch player.timeControlStatus {
        case .waitingToPlayAtSpecifiedRate:
            armStallWatchdog(for: session)   // a mid-stream stall — bound it so a dead socket can't buffer forever
            yield(.buffering(position: position, duration: item.duration,
                             buffered: buffered, provenance: clockProvenance), from: session)
        case .playing:
            stallWatchdog.disarm()   // frames are flowing again — the stall cleared
            releaseStartupTuning(of: item)
            yield(.playing(position: position, duration: item.duration,
                           buffered: buffered, provenance: clockProvenance), from: session)
        case .paused:
            stallWatchdog.disarm()   // user/transport paused — not a stall
            break
        @unknown default:
            break
        }
    }

    /// Styling for natively rendered legible tracks (direct-play embedded WebVTT — sidecar
    /// text subs never reach AVKit; the app overlay draws those). Matches
    /// `SubtitleStyle.standard`: no cue box, a uniform glyph edge, dimmed-white fill —
    /// native rendering composites into the HDR frame, where pure white is drawn at peak
    /// brightness ("only the subtitles have HDR"). Uniform is Apple's ring, the same shape
    /// as the canonical look; the width is the preset's own and there is no knob for ours.
    /// Per the docs the rules apply to WebVTT only; other legible formats keep system
    /// styling. Size is left at the system default (≈5% of video height), which already
    /// scales per screen. Best-effort, not authoritative: a user-customized Subtitles &
    /// Captioning style (Settings > Accessibility) can take precedence over these rules —
    /// by iOS design, not a bug here.
    private static let subtitleStyleRules: [AVTextStyleRule]? = {
        let fg = SubtitleStyle.standard.foreground
        let clear = [0, 0, 0, 0] as [NSNumber]
        let attributes: [String: Any] = [
            kCMTextMarkupAttribute_BackgroundColorARGB as String: clear,
            kCMTextMarkupAttribute_CharacterBackgroundColorARGB as String: clear,
            kCMTextMarkupAttribute_CharacterEdgeStyle as String:
                kCMTextMarkupCharacterEdgeStyle_Uniform as String,
            kCMTextMarkupAttribute_ForegroundColorARGB as String:
                [fg.alpha, fg.red, fg.green, fg.blue].map { NSNumber(value: $0) },
        ]
        return AVTextStyleRule(textMarkupAttributes: attributes).map { [$0] }
    }()

    @discardableResult
    public func load(_ asset: PlayableAsset) async throws -> PlaybackSessionID {
        // Reload-safe: a transcode track switch loads a NEW asset into this same
        // engine, keeping the AVPlayer + its mounted layer (so the swap holds the
        // last frame instead of blinking to black). Detach the previous item's
        // observers first — otherwise the periodic-time observer leaks and the KVO /
        // end observers double-fire. That is also where the new session is opened, which is
        // what makes everything the outgoing item still has in flight stale from here on.
        detachCurrentItem()
        let session = self.session
        yield(.loading, from: session)
        engineSubtitlesDisabled = asset.engineSubtitlesDisabled
        mediaStreams = asset.mediaStreams
        defaultAudioStreamIndex = asset.defaultAudioStreamIndex
        defaultSubtitleStreamIndex = asset.defaultSubtitleStreamIndex
        listsChapterTrack = asset.listsChapterTrack

        let assetOptions: [String: Any]? = asset.httpUserAgent.map { [AVURLAssetHTTPUserAgentKey: $0] }
        let urlAsset = AVURLAsset(url: asset.url, options: assetOptions)
        if let prepareDisplay, !displayPrepared {
            await prepareDisplay(urlAsset, asset.displayHint)
            guard isLive(session) else { throw CancellationError() }
            displayPrepared = true
        }
        let item = AVPlayerItem(asset: urlAsset)
        item.textStyleRules = Self.subtitleStyleRules
        // Startup tuning (see `StartupTuning`) applied HERE — before `replaceCurrentItem`
        // and before the pre-ready resume-seek block below is queued — and deliberately
        // not moved past either: the resume seek is a device-diagnosed livelock fix
        // (see the comment on the resume seek below) and must not be reordered or
        // interleaved with these knob applications. An asset-specific startup buffer
        // (e.g. 1s for local LAN / SMB) takes precedence over `tuning`.
        appliedStartupBufferCap = Self.applyTuning(tuning, assetBuffer: asset.preferredStartupBufferSeconds, to: item)
        currentItem = item

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            // KVO delivers on the main run loop for an AVPlayerItem created here.
            MainActor.assumeIsolated {
                self?.handleStatusChange(item, from: session)
            }
        }

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                self?.emitTimeUpdate(at: time, of: item, from: session)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleEnded(from: session)
            }
        }


        player.replaceCurrentItem(with: item)

        // First of the two deselects: the media selection groups resolve well before
        // `.readyToPlay`, and AVPlayer's automatic selection has already run by then —
        // waiting for readiness would let the first frames ship with a subtitle burned
        // over our own overlay.
        if engineSubtitlesDisabled {
            subtitleDeselectTask = Task { [weak self] in
                await self?.deselectLegible(of: item)
            }
        }

        // The resume seek must land BEFORE readiness, not on .readyToPlay: a
        // pre-ready seek queues against the item and aims the player's FIRST
        // media request at the resume offset. Seeking only after .readyToPlay
        // made AVPlayer load position 0 first (readiness requires media there)
        // and then jump — but a Jellyfin transcode job is producing segments AT
        // the resume offset, and every out-of-window segment request kills and
        // restarts its ffmpeg job. On a 4K stream-copy each restart outran the
        // 3s segment timeout (-12889 "no response for media file") in a
        // kill/restart livelock: black screen, no audio, transport stuck in
        // waiting(minimize stalls) with the buffer parked at the resume offset
        // (device-diagnosed 2026-06-11). Default tolerance, so the resume lands
        // on its segment's first frame: the livelock was diagnosed on this
        // seek, and it has not been re-measured at `seek(to:)`'s zero tolerance.
        if let start = asset.startTime {
            // A window like `seek(to:)`'s (see `SeekWindows`): until this lands,
            // `player.currentTime()` reads 0, and the periodic observer starts publishing the
            // moment the item is ready. Labelled `.observed`, those beats tell a consumer the
            // resume already happened at 00:00 — which after a transcode re-anchor
            // (`load(startTime: B)`) is precisely the evidence that drops a held seek target
            // and snaps the bar to zero.
            let resume = seeks.openingResume()
            item.seek(to: start) { [weak self] finished in
                // Delivered on an arbitrary queue; the windows are main-actor state.
                Task { @MainActor in
                    guard let self else { return }
                    _ = self.seeks.closing(resume, finished: finished)
                    if finished {
                        self.prerollIfIdle(for: item, from: session)
                    }
                }
            }
        }
        return session
    }

    public func play() async {
        hasRequestedPlay = true
        let session = self.session
        player.playImmediately(atRate: desiredRate)
        // Deadline the load: a URL that never reaches `.readyToPlay` (dead mount, stuck segment)
        // can't strand the player on the scrim. Disarmed by the first beat / `.ready` / terminal /
        // detach.
        loadWatchdog.arm { [weak self] in self?.handleLoadTimeout(from: session) }
    }

    /// The item never became playable within the watchdog deadline — surface `.failed` so the
    /// error scrim takes over instead of an endless spinner. Scoped to the session the deadline
    /// was armed for, so a reload's own `play()` cannot be failed by the deadline of the media
    /// it replaced.
    ///
    /// `.loadTimedOut`, not `.assetNotPlayable`: nothing here says the asset is broken, and
    /// borrowing that case put "Couldn't decode this file" on a server that was merely slow.
    /// Internal so a test can deliver a superseded session's expiry by hand.
    func handleLoadTimeout(from session: PlaybackSessionID) {
        guard isLive(session), let item = currentItem else { return }
        logWatchdogExpiry("load", of: item)
        yield(.failed(.loadTimedOut), from: session)
    }

    /// A mid-playback stall (`.buffering`) never recovered within the watchdog deadline — surface
    /// `.failed(.networkStalled)` so the "stream stalled and didn't recover" scrim + manual retry
    /// take over instead of an eternal spinner. Session-scoped exactly like `handleLoadTimeout`.
    func handleStallTimeout(from session: PlaybackSessionID) {
        guard isLive(session), let item = currentItem else { return }
        logWatchdogExpiry("stall", of: item)
        yield(.failed(.networkStalled), from: session)
    }

    /// A watchdog giving up is the one moment where "it just spun forever" becomes a report,
    /// and the useful half is what the engine was doing when it gave up. Everything but the
    /// request logs is read before the `.failed` above reaches the app: that beat is what tears
    /// the engine down, and a snapshot read after it found no item and logged a line of dashes.
    private func logWatchdogExpiry(_ kind: String, of item: AVPlayerItem) {
        let snapshot = syncSnapshot(of: item)
        Task { [player, failureLog] in
            let snapshot = await Self.addingRequestLogs(of: item, playedBy: player, to: snapshot)
            failureLog.error(
                """
                AVKit \(kind) watchdog expired: \(snapshot.logSummary) \
                hlsRequests=\(snapshot.accessLogDetail) hlsErrors=\(snapshot.failedRequestDetail)
                """)
            Log.playback.error("AVKit \(kind, privacy: .public) watchdog hlsErrors=\(snapshot.errorLogDetail, privacy: .private)")
        }
    }

    public func pause() async {
        let session = self.session
        player.pause()
        stallWatchdog.disarm()   // an explicit pause is never a stall
        if let item = currentItem, item.status == .readyToPlay {
            let position = player.currentTime()
            yield(.paused(
                position: position,
                duration: item.duration,
                buffered: Self.bufferedEnd(of: item, at: position),
                provenance: clockProvenance
            ), from: session)
        }
    }

    public func beat(at times: [CMTime]) async {
        removeBoundaryObserver()
        guard let item = currentItem, !times.isEmpty else { return }
        let session = self.session
        boundaryObserverToken = player.addBoundaryTimeObserver(
            forTimes: times.map(NSValue.init(time:)), queue: .main
        ) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The observer fires as a time is passed, and the clock can still read a hair
                // before it.
                let now = self.player.currentTime()
                let reached = times.filter { $0 > now && CMTimeGetSeconds($0 - now) < 0.1 }.min()
                self.emitTimeUpdate(at: reached ?? now, of: item, from: session)
            }
        }
    }

    private func removeBoundaryObserver() {
        guard let token = boundaryObserverToken else { return }
        player.removeTimeObserver(token)
        boundaryObserverToken = nil
    }

    public func setRate(_ rate: Float) async {
        desiredRate = rate
        // defaultRate is the rate play() resumes at; rate is the live rate.
        player.defaultRate = rate
        // A paused player starts when its rate is set. A waiting one keeps the rate it was asked
        // to play at, and starts at that, whatever `defaultRate` says by then.
        if player.timeControlStatus != .paused {
            player.rate = rate
        }
    }

    /// **Seek-settle contract (see `PlaybackEngine.seek(to:)`).** AVKit's `.observed` is the
    /// WEAK form: "no `seek(to:)` call is outstanding", i.e. AVPlayer returned
    /// `finished == true` from the latest one. That is the strongest completion signal this
    /// engine has — there is no clock-convergence test. So an `.observed` beat here
    /// promises the seek RESOLVED; that it resolved AT the target is the zero tolerance below.
    ///
    /// The window this opens splits by beat kind. The pre-seek echo below carries the TARGET,
    /// so it is `.projected` — display-safe, and the only forward guess this engine makes.
    /// Everything else published inside the window (the periodic observer's ticks, the
    /// `timeControlStatus` KVO's edges, a `pause()` landing here) carries
    /// `player.currentTime()`, which still reads the PRE-seek clock: `.stale`, shown nowhere.
    /// A superseded seek observes nothing: the newest call owns every subsequent beat.
    public func seek(to time: CMTime) async {
        // The protocol documents this call as a no-op with no item loaded, and without the
        // guard it was not one: the counter below opened a settle window, and AVFoundation
        // promises nothing about invoking a seek completion when there is no `currentItem` to
        // seek — an unresolved one strands the caller (a scrub commit) inside the await AND
        // leaves the slot open, which labels every later beat `.stale`. (Measured on iOS 26 it
        // resolves `finished == false`, so the leak self-closes there; that is AVFoundation's
        // choice on one OS, not a contract to build the commit path on.)
        guard currentItem != nil else { return }
        let session = self.session
        // Opened BEFORE the echo below: that beat carries the target, not an observed
        // clock, so it is the first `.projected` beat of this seek's window. See `SeekWindows`.
        let seek = seeks.opening()
        // The viewer asked again during a stall, so the wait starts over.
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate, currentItem?.status == .readyToPlay {
            stallWatchdog.disarm()
            armStallWatchdog(for: session)
        }
        // A seek OUTSIDE the buffered range is a real media fetch, but a PAUSED
        // player performs it without ever entering .waitingToPlayAtSpecifiedRate
        // — and the drag-scrub flow always pauses before seeking, so on a
        // transcode the whole multi-second fetch would otherwise read as a dead
        // paused frame (no stall beat, no scrim). Emit the fetch explicitly.
        if let item = currentItem, item.status == .readyToPlay,
           Self.bufferedEnd(of: item, at: time) == nil {
            seekFetchWatchdog.arm { [weak self] in self?.handleStallTimeout(from: session) }
            yield(.buffering(position: time, duration: item.duration,
                             buffered: nil, provenance: .projected), from: session)
        }
        // Zero tolerance. With the default, a seek whose segment is still on the way resolves
        // at once on that segment's first frame, and a Jellyfin remux of a long-GOP source cuts
        // 13 s segments: a scrub to 14:04 landed at 13:51. A scrub commits one seek, on
        // release, so the exact decode runs once.
        let finished = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        if seeks.isNewest(seek) { seekFetchWatchdog.disarm() }   // landed or not, nothing waits on the fetch now
        // Only a landing publishes. A seek AVPlayer cancelled for a newer one closes its own
        // window: a `.paused` beat from it would wipe the newer call's `.buffering` and present
        // a bare paused UI while that fetch is still in flight (device-found: drag → buffering →
        // re-drag before the scrim closed showed paused, no scrim). A landing closes the older
        // windows with its own, because gating the beat on every window having closed made the
        // winner's beat depend on the losers' continuations having been resumed first: a paused
        // player then published no post-seek beat at all and the scrim never cleared.
        guard seeks.closing(seek, finished: finished) else { return }
        // Land the post-seek truth for a paused player: the periodic observer is
        // quiet while paused, so without this beat the stall above never clears
        // until the user resumes. (Playing/waiting outcomes are covered by the
        // timeControlStatus KVO + periodic ticks.)
        if player.timeControlStatus == .paused,
           let item = currentItem, item.status == .readyToPlay {
            let position = player.currentTime()
            yield(.paused(
                position: position,
                duration: item.duration,
                buffered: Self.bufferedEnd(of: item, at: position),
                provenance: .observed
            ), from: session)
        }
    }

    public func setAudioTrack(_ track: AudioTrack) async {
        await select(trackID: track.id, characteristic: .audible)
        // AVFoundation re-applies its automatic media selection criteria when a selection is
        // made in ANOTHER group, so picking the server's preferred audio track resurrects the
        // system-language legible option the two deselects had just cleared. Turning
        // `appliesMediaSelectionCriteriaAutomatically` off would stop that at the source, but
        // it is also what picks the INITIAL audio track: the app only re-points audio when the
        // Jellyfin preference disagrees with the engine's pick, so automatic selection has to
        // stay on and the deselect follows the audible selection instead.
        if engineSubtitlesDisabled, let item = currentItem {
            await deselectLegible(of: item)
        }
    }

    public func setSubtitleTrack(_ track: SubtitleTrack?) async {
        // The asset draws its own subtitles; selecting a legible option would render a
        // second copy under the client overlay. The refusal applies for the lifetime
        // of the asset; deselect (`nil`) still works.
        if track != nil, engineSubtitlesDisabled {
            Log.playback.info("setSubtitleTrack ignored: this asset renders subtitles client-side")
            return
        }
        guard let group = await legibleGroup() else { return }
        guard let track else {
            currentItem?.select(nil, in: group)
            return
        }
        await select(trackID: track.id, characteristic: .legible)
    }

    /// Turn AVFoundation's legible rendering off for `item`. Idempotent, and a no-op
    /// for an asset with no legible group at all.
    private func deselectLegible(of item: AVPlayerItem) async {
        guard let asset = item.asset as? AVURLAsset,
              let group = try? await asset.loadMediaSelectionGroup(for: .legible)
        else { return }
        // A reload/teardown between the await and here means this item is superseded.
        guard !Task.isCancelled, currentItem === item else { return }
        item.select(nil, in: group)
    }

    public func teardown() async {
        detachCurrentItem()
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentItem = nil
        engineSubtitlesDisabled = false
        mediaStreams = []
        defaultAudioStreamIndex = nil
        defaultSubtitleStreamIndex = nil
        continuation.finish()
    }

    /// Tears down the current item's observers + async inventory load. Shared by
    /// `teardown()` (full stop) and `load()` (reload-safe: a track switch installs a
    /// new item on the same player). Deliberately does NOT finish the state stream or
    /// drop the AVPlayer, so a reload keeps the surface — and the layer — alive.
    private func detachCurrentItem() {
        // Everything below belongs to media on its way out, and everything it still has in
        // flight — a KVO block already on the run loop, an inventory load mid-await, an armed
        // watchdog, a seek completion — carries the session it was installed for. Opening the
        // next session here is what makes all of it stale at once.
        phase = phase.opening()
        hasRequestedPlay = false
        appliedStartupBufferCap = false
        player.cancelPendingPrerolls()
        // The discarded item owns every outstanding seek, and their completions may never
        // arrive, or arrive long after the next stream is playing. Left open, those windows
        // would label every beat of the NEXT stream `.stale`.
        seeks.closeAll()
        loadWatchdog.disarm()   // teardown or reload — cancel the deadline (play() re-arms on reload)
        disarmStallDeadlines()  // and any pending stall — a reload/teardown supersedes it
        inventoryTask?.cancel()
        inventoryTask = nil
        subtitleDeselectTask?.cancel()
        subtitleDeselectTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        removeBoundaryObserver()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    public func debugSnapshot() async -> PlaybackDebugInfo {
        guard let item = currentItem else { return .empty }
        var info = await Self.addingRequestLogs(of: item, playedBy: player, to: syncSnapshot(of: item))
        // The media-selection groups are the debug overlay's alone, so no failure waits for them.
        // They give the engine's TRUE selection — what's actually audible/legible right now,
        // which is what answers "I picked a subtitle but nothing renders".
        if let asset = item.asset as? AVURLAsset {
            let audibleGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
            let legibleGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
            let selection = item.currentMediaSelection
            info.legibleOptions = legibleGroup?.options.map(\.displayName) ?? []
            info.selectedAudible = audibleGroup.flatMap { selection.selectedMediaOption(in: $0)?.displayName }
            info.selectedLegible = legibleGroup.flatMap { selection.selectedMediaOption(in: $0)?.displayName }
        }
        return info
    }

    /// Everything about `item` and the player that can be read without suspending. Split out of
    /// `debugSnapshot()` so a failure can capture it inline, ahead of the `.failed` beat that may
    /// tear the engine down — see `logWatchdogExpiry`.
    private func syncSnapshot(of item: AVPlayerItem) -> PlaybackDebugInfo {
        var info = PlaybackDebugInfo()

        let size = item.presentationSize
        if size.width > 0, size.height > 0 {
            info.presentationWidth = Int(size.width)
            info.presentationHeight = Int(size.height)
        }

        // Transport truth: the discriminator for "never plays, no error".
        info.transportState = {
            switch player.timeControlStatus {
            case .paused: return "paused"
            case .playing: return "playing"
            case .waitingToPlayAtSpecifiedRate:
                let reason: String
                switch player.reasonForWaitingToPlay {
                case .toMinimizeStalls: reason = "minimize stalls"
                case .evaluatingBufferingRate: reason = "evaluating buffer rate"
                case .noItemToPlay: reason = "no item"
                case .interstitialEvent: reason = "interstitial"
                case .waitingForCoordinatedPlayback: reason = "coordinated playback"
                default: reason = "unknown"
                }
                return "waiting (\(reason))"
            @unknown default: return "unknown"
            }
        }()

        info.itemStatus = {
            switch item.status {
            case .readyToPlay: return "ready"
            case .failed: return "failed"
            case .unknown: return "unknown"
            @unknown default: return "unknown"
            }
        }()

        if let videoTrack = item.tracks.first(where: { $0.assetTrack?.mediaType == .video }) {
            let fps = Double(videoTrack.currentVideoFrameRate)
            info.renderedFrameRate = fps > 0 ? fps : nil
        }

        // Buffered = contiguous with the playhead ONLY. The old `.last.end - now`
        // read 1408s "buffered" while the playhead sat at 0 with nothing under
        // it — the buffered range was parked at a resume offset the playhead
        // never reached. loadedRanges carries every range so that state is
        // visible instead of averaged away.
        let now = item.currentTime()
        if CMTimeGetSeconds(now).isFinite {
            info.playheadSeconds = CMTimeGetSeconds(now)
            if let end = Self.bufferedEnd(of: item, at: now) {
                info.bufferedSeconds = max(0, CMTimeGetSeconds(end) - CMTimeGetSeconds(now))
            }
        }
        info.loadedRanges = item.loadedTimeRanges.compactMap { value in
            let range = value.timeRangeValue
            let start = CMTimeGetSeconds(range.start)
            let end = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
            guard start.isFinite, end.isFinite else { return nil }
            return String(format: "%.1f–%.1f", start, end)
        }

        return info
    }

    /// `snapshot` with what `item`'s access and error logs hold. An item reads its logs through
    /// the player: it still has them after the player lets go of it, but once the player is
    /// released both come back nil, however long the item is held.
    private static func addingRequestLogs(
        of item: AVPlayerItem, playedBy player: AVPlayer, to snapshot: PlaybackDebugInfo
    ) async -> PlaybackDebugInfo {
        defer { withExtendedLifetime(player) {} }
        var info = snapshot

        // Access log: the negative sentinel means "not yet measured".
        if let events = await item.accessLog?.events, !events.isEmpty {
            if let event = events.last {
                info.indicatedBitrate = event.indicatedBitrate > 0 ? event.indicatedBitrate : nil
                info.observedBitrate = event.observedBitrate > 0 ? event.observedBitrate : nil
                info.droppedVideoFrames = event.numberOfDroppedVideoFrames >= 0 ? event.numberOfDroppedVideoFrames : nil
                info.stallCount = event.numberOfStalls >= 0 ? event.numberOfStalls : nil
                info.bytesTransferred = event.numberOfBytesTransferred > 0 ? event.numberOfBytesTransferred : nil
            }
            // The whole sequence, oldest first — WHICH resources the player asked for, in
            // order. `item.error` names a code and the error log names the request that failed;
            // only this says what was requested BEFORE it, which is the difference between
            // "the player asked for the resume segment and the server dropped it" and "the
            // player asked for segment 0 and the server restarted the encode underneath it".
            // `playbackStartOffset` is where in the playlist AVFoundation actually began —
            // not necessarily where the app seeked to.
            info.accessLogTail = events.map { e in
                let path = e.uri.flatMap(Self.redactedTail(of:)) ?? "—"
                return """
                    \(path) reqs=\(e.numberOfMediaRequests) \
                    bytes=\(e.numberOfBytesTransferred) \
                    ibr=\(Self.rounded(e.indicatedBitrate)) \
                    obr=\(Self.rounded(e.observedBitrate)) \
                    startOffset=\(Self.rounded(e.playbackStartOffset)) \
                    watched=\(Self.rounded(e.durationWatched)) \
                    session=\(e.playbackSessionID ?? "—")
                    """
            }
        }

        // HLS error log: segment fetch/parse failures retry silently and never
        // fail the item — a never-starting stream usually confesses here. The
        // URI is reduced to its trailing path (query stripped — that's where
        // the ApiKey lives) so the log names WHICH resource failed: playlist,
        // init segment, or a specific media segment.
        if let events = await item.errorLog?.events, !events.isEmpty {
            // Whole log, not a tail: the sequence is the diagnosis. Path FIRST so an entry
            // reads as "this request, this outcome", and stamped with the access log's
            // `playbackSessionID` so the two logs join on more than their ordering.
            info.failedRequests = events.map { e in
                let path = e.uri.flatMap(Self.redactedTail(of:)) ?? "—"
                return "\(path) status=\(e.errorStatusCode) \(e.errorDomain) session=\(e.playbackSessionID ?? "—")"
            }
            info.errorLogTail = zip(info.failedRequests, events).map { "\($0): \($1.errorComment ?? "—")" }
        }

        return info
    }

    // MARK: - Private

    /// KVO on the item's `status`. Internal, not private, so a test can drive it with a
    /// superseded session — see `session`.
    ///
    /// The stamp is the whole reason a reload can't poison the new session: KVO blocks are
    /// delivered on the main run loop, so one queued against the OUTGOING item still runs after
    /// `load()` replaced it, and a transcode re-anchor kills the outgoing encode job seconds
    /// before the replacement is attached — which is exactly when that item fails on its yanked
    /// playlist (`CoreMediaErrorDomain -19602` on the session's `master.m3u8`,
    /// device-confirmed). Published from the session this observer was installed for, that dead
    /// item's `.failed` never leaves the engine; without it the app shows "Couldn't decode this
    /// file" over a reload that is buffering perfectly well.
    func handleStatusChange(_ item: AVPlayerItem, from session: PlaybackSessionID) {
        switch item.status {
        case .readyToPlay:
            guard isLive(session) else { break }   // a dead item disarms nothing
            loadWatchdog.disarm()   // item is playable — the load succeeded
            // Played before it was ready, the player may already be waiting for more of the
            // stream: that edge came before ready and armed nothing, and no later one will.
            if player.timeControlStatus == .waitingToPlayAtSpecifiedRate { armStallWatchdog(for: session) }
            // Loaded while the iOS presentation slide-up is still settling (`play()` hasn't been
            // called yet): prime the hardware video/audio decoders now at rate 0 so the first
            // frame is already decoded the instant the slide-up finishes, without advancing
            // playback underneath the cover. Guarded on `seeks.provenance == .observed` so a
            // pre-ready resume seek finishes before preroll (avoiding a position-0 prime on a
            // resumed Jellyfin transcode).
            prerollIfIdle(for: item, from: session)
            // (The resume seek already happened at load time, pre-ready — see
            // load(). Seeking here re-targeted an already-position-0 player.)
            // Media-selection groups load asynchronously: the synchronous
            // `mediaSelectionGroup(forMediaCharacteristic:)` accessor is
            // deprecated and returns nil/incomplete data before the property
            // loads — which dropped the subtitle list on device. Resolve the
            // inventory on the actor, then emit .ready; duration is ready now.
            let duration = item.duration
            inventoryTask = Task { [weak self] in
                guard let self else { return }
                async let chapters = self.chapterTrack(of: item)
                let tracks = await self.loadTrackInventory(of: item)
                // The stamp, not `Task.isCancelled`: this task is spawned at `.readyToPlay`
                // and only cancelled inside the NEXT `load()` — seconds into a re-anchor —
                // so the outgoing item's inventory can land long after the reload armed.
                self.yield(.ready(duration: duration, tracks: tracks, chapters: await chapters), from: session)
            }
        case .failed:
            logItemFailure(item, from: session)
            yield(.failed(.assetNotPlayable), from: session)
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    /// The item never became playable. `item.error` names a CoreMedia code and nothing else —
    /// `-19602` after a transcode re-anchor says a request failed, not WHICH one — so the
    /// engine's full diagnosis rides along: the request SEQUENCE
    /// (`hlsRequests=`, the access log, oldest first) then the failures within it
    /// (`hlsErrors=`, the error log, each naming its URI's trailing path and status), plus the
    /// transport state and the playhead versus what is actually loaded. Exactly what
    /// `logWatchdogExpiry` prints, for the failure that arrives on its own instead of on a
    /// deadline.
    ///
    /// `hlsRequests=none` is not "nothing was requested": an access-log event is a *playback*
    /// session record, so it is only filed once media flows. A load that dies on a playlist
    /// leaves it empty and the error log holds the whole account (verified against a loopback
    /// server that serves the master and hangs up on the variant).
    ///
    /// Everything but the request logs is read BEFORE the `.failed` beat below, for the same
    /// reason the watchdog's is: that beat is what tears the engine down.
    ///
    /// The session is named because the whole question a re-anchor failure raises is which
    /// stream died — the reload's replacement, or the item it superseded, still mounted and
    /// still failing on the playlist whose encode job the reload just killed.
    ///
    /// domain+code+localizedDescription are the actionable, token-free bits; the asset URL is
    /// hashed because it embeds the ApiKey, and `errorLogDetail` is `.private` because it
    /// appends CoreMedia's own free text (see `PlaybackDebugInfo.errorLogDetail`).
    private func logItemFailure(_ item: AVPlayerItem, from session: PlaybackSessionID) {
        let snapshot = syncSnapshot(of: item)
        let live = session == self.session
        let nsError = item.error as NSError?
        let underlying = nsError?.userInfo[NSUnderlyingErrorKey] as? NSError
        Task { [player, failureLog] in
            let snapshot = await Self.addingRequestLogs(of: item, playedBy: player, to: snapshot)
            failureLog.error(
                """
                AVPlayerItem failed: domain=\(nsError?.domain ?? "nil") code=\(nsError?.code ?? 0) \
                desc=\(nsError?.localizedDescription ?? "nil") \
                underlying=\(underlying.map { "\($0.domain) code=\($0.code)" } ?? "nil") \
                session=\(session.description) live=\(live) \(snapshot.logSummary) \
                hlsRequests=\(snapshot.accessLogDetail) hlsErrors=\(snapshot.failedRequestDetail)
                """
            )
            Log.playback.error(
                """
                AVPlayerItem failed: session=\(session.description, privacy: .public) \
                hlsErrors=\(snapshot.errorLogDetail, privacy: .private) \
                url=\((item.asset as? AVURLAsset)?.url.absoluteString ?? "<no-url>", privacy: .private(mask: .hash))
                """
            )
        }
    }

    /// `didPlayToEndTimeNotification`, stamped like the status KVO and for the same reason: the
    /// observer is removed by `detachCurrentItem`, but a block already enqueued on the main
    /// queue still runs — and a stale `.ended` would end the app's session (stop report,
    /// auto-advance to the next episode) on top of a reload that is still buffering.
    /// Internal so a test can deliver a superseded session's notification by hand.
    func handleEnded(from session: PlaybackSessionID) {
        yield(.ended, from: session)
    }

    /// The periodic observer, scoped to the item it was installed on and stamped with that
    /// item's session. The readiness test that remains is NOT an identity check — the stamp is
    /// that — it is what keeps a pre-ready tick's 00:00 clock and indefinite duration off the
    /// stream. Internal so a test can deliver a superseded session's tick by hand.
    func emitTimeUpdate(at time: CMTime, of item: AVPlayerItem, from session: PlaybackSessionID) {
        guard item.status == .readyToPlay else { return }
        guard isLive(session) else { return }   // a dead item disarms no watchdog
        loadWatchdog.disarm()   // a periodic beat = the item is live; without this a redundant
                                // play() while already playing (lock-screen/Bluetooth) re-arms the
                                // watchdog with no timeControlStatus KVO to disarm it → false timeout
        let buffered = Self.bufferedEnd(of: item, at: time)
        switch player.timeControlStatus {
        case .paused:
            stallWatchdog.disarm()
            yield(.paused(position: time, duration: item.duration,
                          buffered: buffered, provenance: clockProvenance), from: session)
        case .waitingToPlayAtSpecifiedRate:
            armStallWatchdog(for: session)   // periodic tick caught a stall the KVO edge didn't
            yield(.buffering(position: time, duration: item.duration,
                             buffered: buffered, provenance: clockProvenance), from: session)
        case .playing:
            stallWatchdog.disarm()
            releaseStartupTuning(of: item)
            yield(.playing(position: time, duration: item.duration,
                           buffered: buffered, provenance: clockProvenance), from: session)
        @unknown default:
            stallWatchdog.disarm()
            releaseStartupTuning(of: item)
            yield(.playing(position: time, duration: item.duration,
                           buffered: buffered, provenance: clockProvenance), from: session)
        }
    }

    /// Primes decoders at `desiredRate` while `rate == 0` and no pre-ready resume seek is open.
    private func prerollIfIdle(for item: AVPlayerItem, from session: PlaybackSessionID) {
        guard isLive(session),
              !hasRequestedPlay,
              seeks.provenance == .observed,
              item.status == .readyToPlay,
              player.status == .readyToPlay,
              player.rate == 0
        else { return }
        player.preroll(atRate: desiredRate) { _ in }
    }

    /// Applies the effective startup buffer cap (asset override or `tuning`) to a freshly built
    /// item. A `nil` value leaves the property untouched rather than resetting it.
    private static func applyTuning(
        _ tuning: StartupTuning,
        assetBuffer: Double?,
        to item: AVPlayerItem
    ) -> Bool {
        guard let seconds = assetBuffer ?? tuning.preferredForwardBufferSeconds else { return false }
        item.preferredForwardBufferDuration = seconds
        return true
    }

    /// Hands the forward buffer back to AVFoundation once the item plays. Held past startup,
    /// the target caps how far AVPlayer reads ahead for the whole session, and the progress
    /// bar's buffered layer sits on the playhead. 0 is AVFoundation's own default: it picks
    /// the duration.
    private func releaseStartupTuning(of item: AVPlayerItem) {
        guard appliedStartupBufferCap else { return }
        appliedStartupBufferCap = false
        item.preferredForwardBufferDuration = 0
    }

    /// Trailing path of an HLS resource URI with the query dropped (the query
    /// is where the ApiKey lives): "main/123.mp4". Enough to tell playlist vs
    /// init vs media segment apart without leaking credentials.
    static func redactedTail(of uri: String) -> String? {
        guard let components = URLComponents(string: uri) else { return nil }
        // `.path` drops the query, which is where the ApiKey lives — the redaction is
        // structural, not a filter, so a new query parameter can never leak through it.
        let parts = components.path.split(separator: "/")
            .filter { !Self.isOpaqueIdentifier($0) }
        guard !parts.isEmpty else { return nil }
        return parts.suffix(3).joined(separator: "/")
    }

    /// A path component that is a bare hex/UUID id — the item and media-source ids Jellyfin
    /// puts mid-path. Dropped so a tail reads `hls1/main/47.mp4` or `videos/master.m3u8`
    /// instead of spending its slots on an id that names no resource.
    private static func isOpaqueIdentifier(_ component: Substring) -> Bool {
        let hex = component.filter { $0 != "-" }
        return hex.count >= 32 && hex.allSatisfy(\.isHexDigit)
    }

    /// Access-log doubles read `-1` where AVFoundation has not measured them yet, and carry
    /// absurd precision where it has.
    private static func rounded(_ value: Double) -> String {
        value < 0 ? "—" : String(format: "%.1f", value)
    }

    /// End of the loaded range containing `time` — the absolute media time the
    /// contiguous buffer around the playhead extends to. A seek inside this range
    /// completes without touching the network, so it feeds the progress bar's
    /// "instant seek" layer. Nil when nothing around the playhead is buffered.
    private static func bufferedEnd(of item: AVPlayerItem, at time: CMTime) -> CMTime? {
        bufferedEnd(in: item.loadedTimeRanges.map(\.timeRangeValue), at: time)
    }

    /// A direct file's range starts exactly where a seek landed, and AVPlayer's running clock
    /// cuts that time down to a whole nanosecond: playback from 85985/600 s first reads a third
    /// of a nanosecond before its own range. So a range's start is cut down the same way.
    nonisolated static func bufferedEnd(in ranges: [CMTimeRange], at time: CMTime) -> CMTime? {
        ranges.first { range in
            let start = CMTimeConvertScale(
                range.start, timescale: 1_000_000_000, method: .roundTowardNegativeInfinity)
            return start <= time && time < range.end
        }?.end
    }

    /// The chapters of the asset's chapter track, under the first language the track titles them
    /// in. A match on the viewer's languages finds nothing in a track whose titles name no
    /// language, which is how most MP4 muxers write one. Empty for an asset with no chapter
    /// track: AVFoundation does not read an MP4's `chpl` list.
    private func chapterTrack(of item: AVPlayerItem) async -> [Chapter] {
        guard listsChapterTrack, let asset = item.asset as? AVURLAsset,
              let locale = try? await asset.load(.availableChapterLocales).first,
              let groups = try? await asset.loadChapterMetadataGroups(withTitleLocale: locale)
        else { return [] }
        var stored: [StoredChapter] = []
        for group in groups where group.timeRange.start.isNumeric {
            let title = group.items.first { $0.commonKey == .commonKeyTitle }
            stored.append(StoredChapter(
                start: CMTimeConvertScale(group.timeRange.start, timescale: 1_000_000_000, method: .default).value,
                name: try? await title?.load(.stringValue)))
        }
        return stored.chapters(from: 0)
    }

    /// The codec and the channel count of each of the asset's audio tracks, in track order. A
    /// stream of playlists has no tracks to list.
    private static func audioTrackFormats(of asset: AVURLAsset) async -> [AVKitTrackNaming.AudioFormat] {
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return [] }
        var formats: [AVKitTrackNaming.AudioFormat] = []
        for track in tracks {
            guard let description = try? await track.load(.formatDescriptions).first else { return [] }
            formats.append(.init(
                subType: description.mediaSubType.rawValue,
                channels: Int(description.audioStreamBasicDescription?.mChannelsPerFrame ?? 0)))
        }
        return formats
    }

    /// The channel count of the audio track the item has enabled. A stream of playlists lists
    /// the track it is playing here, though its asset lists none.
    private static func playingAudioChannels(of item: AVPlayerItem) async -> Int? {
        for track in item.tracks where track.isEnabled {
            guard let source = track.assetTrack, source.mediaType == .audio,
                  let description = try? await source.load(.formatDescriptions).first,
                  let channels = description.audioStreamBasicDescription?.mChannelsPerFrame, channels > 0
            else { continue }
            return Int(channels)
        }
        return nil
    }

    private func loadTrackInventory(of item: AVPlayerItem) async -> TrackInventory {
        guard let asset = item.asset as? AVURLAsset else { return .empty }

        // The groups, audio formats, and active channel count are independent — load them
        // concurrently so the track menus and readiness surface one round-trip sooner instead of
        // waiting on `playingAudioChannels` sequentially at the end.
        async let audibleTask = asset.loadMediaSelectionGroup(for: .audible)
        async let legibleTask = asset.loadMediaSelectionGroup(for: .legible)
        async let formats = Self.audioTrackFormats(of: asset)
        async let channels = Self.playingAudioChannels(of: item)
        let audibleGroup = try? await audibleTask
        let legibleGroup = try? await legibleTask

        let audio = audioTracks(from: audibleGroup, formats: await formats)
        let subtitles = subtitleTracks(from: legibleGroup)
        // Second of the two deselects, BEFORE the selection is read: AVPlayer can
        // re-apply its automatic legible selection between `load()` and readiness, and
        // a selection read after this is the honest one — the inventory must not ship
        // a `selectedSubtitleID` for a track nothing renders.
        if engineSubtitlesDisabled, let legibleGroup {
            item.select(nil, in: legibleGroup)
        }
        let selection = item.currentMediaSelection
        logTrackDiagnostics(audible: audibleGroup, legible: legibleGroup, audio: audio, subtitles: subtitles)
        return TrackInventory(
            audio: audio,
            subtitles: subtitles,
            selectedAudioID: Self.selectedID(in: audibleGroup, selection: selection),
            selectedSubtitleID: Self.selectedID(in: legibleGroup, selection: selection),
            playingAudioChannels: await channels
        )
    }

    /// The id (an `.avKitOption` index) of the option the engine is currently
    /// playing in `group`, so the UI can show it pre-selected.
    private static func selectedID(in group: AVMediaSelectionGroup?, selection: AVMediaSelection) -> TrackID? {
        guard
            let group,
            let option = selection.selectedMediaOption(in: group),
            let index = group.options.firstIndex(of: option)
        else { return nil }
        return .avKitOption(index)
    }

    /// `id` is the option's index within its *full* selection group (not the
    /// filtered display list), so `select(trackID:)` can index straight back in
    /// even though forced-only subtitles are hidden from the menu. The label
    /// comes from `JellyfinTrackMatcher.name`, so a track never surfaces a bare "Unknown".
    private func audioTracks(
        from group: AVMediaSelectionGroup?, formats: [AVKitTrackNaming.AudioFormat]
    ) -> [AudioTrack] {
        guard let group else { return [] }
        let details = AVKitTrackNaming.audioDetails(
            of: formats, pairedWith: group.options.map { $0.mediaSubTypes.map(\.uint32Value) })
        let languages = group.options.map(Self.language(of:))
        // The manifest never carries codec metadata — the detail line comes from the option's
        // server stream when it has one, and else from the file's own tracks when the asset
        // is a file.
        let matched = JellyfinTrackMatcher.matchedAudioStreams(
            optionLanguages: languages, streams: mediaStreams, defaultStreamIndex: defaultAudioStreamIndex)
        return group.options.enumerated().map { index, option in
            AudioTrack(
                id: .avKitOption(index),
                displayName: JellyfinTrackMatcher.name(
                    kind: .audio,
                    optionDisplayName: option.displayName,
                    optionLanguage: languages[index],
                    ordinal: index + 1,
                    matched: matched[index]
                ),
                languageCode: languages[index],
                detailLabel: matched[index]?.trackDetailLabel ?? details?[index]
            )
        }
    }

    private func subtitleTracks(from group: AVMediaSelectionGroup?) -> [SubtitleTrack] {
        guard let group else { return [] }
        // AVFoundation adds options of its own to a stream with audio: a transcription of the
        // speech, and translations of the stream's subtitles. They are no part of the file.
        let displayed = group.options.enumerated().filter {
            !$0.element.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
                && !$0.element.hasMediaCharacteristic(.machineGenerated)
        }
        var result: [SubtitleTrack] = []
        var ordinal = 0
        for (index, option) in displayed {
            ordinal += 1
            let lang = Self.language(of: option)
            let matched = JellyfinTrackMatcher.matchedStream(
                kind: .subtitle,
                optionLanguage: lang,
                optionCount: displayed.count,
                streams: mediaStreams,
                defaultStreamIndex: defaultSubtitleStreamIndex
            )
            result.append(SubtitleTrack(
                id: .avKitOption(index),
                displayName: JellyfinTrackMatcher.name(
                    kind: .subtitle,
                    optionDisplayName: option.displayName,
                    optionLanguage: lang,
                    ordinal: ordinal,
                    matched: matched
                ),
                languageCode: lang,
                isForced: false,
                detailLabel: matched?.trackDetailLabel,
                isExternal: matched?.isExternal ?? false,
                isSDH: (matched?.isHearingImpaired ?? false) || TrackDisplay.subtitleMarks(inTitle: option.displayName).isSDH
            ))
        }
        return result
    }

    private static func language(of option: AVMediaSelectionOption) -> String? {
        option.extendedLanguageTag ?? option.locale?.language.languageCode?.identifier
    }

    /// Dumps the raw media-selection options so a device run reveals exactly
    /// what AVFoundation exposed for this stream (counts, names, language tags,
    /// forced flags) — the ground truth behind "audio shows unknown / subtitle
    /// missing" reports. Names here are not sensitive (e.g. "Unknown"/"English").
    private func logTrackDiagnostics(
        audible: AVMediaSelectionGroup?,
        legible: AVMediaSelectionGroup?,
        audio: [AudioTrack],
        subtitles: [SubtitleTrack]
    ) {
        func describe(_ group: AVMediaSelectionGroup?) -> String {
            guard let group else { return "nil" }
            if group.options.isEmpty { return "empty" }
            return group.options.enumerated().map { index, opt in
                let lang = opt.extendedLanguageTag ?? "—"
                let forced = opt.hasMediaCharacteristic(.containsOnlyForcedSubtitles) ? " forced" : ""
                return "[\(index) '\(opt.displayName)' lang=\(lang) type=\(opt.mediaType.rawValue)\(forced)]"
            }.joined(separator: " ")
        }
        let serverStreams = mediaStreams
            .filter { $0.kind == .audio || $0.kind == .subtitle }
            .map { "[\($0.index) \($0.kind.rawValue) '\($0.displayTitle ?? "—")' lang=\($0.language ?? "—")\($0.isExternal ? " ext" : "")]" }
            .joined(separator: " ")
        Log.playback.info(
            """
            AVKit tracks: audible=\(audible?.options.count ?? -1, privacy: .public) \
            legible=\(legible?.options.count ?? -1, privacy: .public) \
            → audio=\(audio.count, privacy: .public) subs=\(subtitles.count, privacy: .public) | \
            audible: \(describe(audible), privacy: .public) | \
            legible: \(describe(legible), privacy: .public) | \
            server[defA=\(self.defaultAudioStreamIndex ?? -1, privacy: .public) defS=\(self.defaultSubtitleStreamIndex ?? -1, privacy: .public)]: \
            \(serverStreams.isEmpty ? "none" : serverStreams, privacy: .public)
            """
        )
    }

    private func legibleGroup() async -> AVMediaSelectionGroup? {
        guard let asset = currentItem?.asset as? AVURLAsset else { return nil }
        return try? await asset.loadMediaSelectionGroup(for: .legible)
    }

    private func select(trackID: TrackID, characteristic: AVMediaCharacteristic) async {
        // This engine only ever vends `.avKitOption` ids; any other namespace
        // (a Jellyfin stream index from the transcode path) is not ours to honor.
        guard
            let index = trackID.avKitOptionIndex,
            let asset = currentItem?.asset as? AVURLAsset,
            let group = try? await asset.loadMediaSelectionGroup(for: characteristic),
            group.options.indices.contains(index)
        else { return }
        currentItem?.select(group.options[index], in: group)
    }
}
