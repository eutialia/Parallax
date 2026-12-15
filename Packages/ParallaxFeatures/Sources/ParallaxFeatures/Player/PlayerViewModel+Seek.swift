import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

extension PlayerViewModel {
    /// Ends the standing hold. The flight is the hold's meaning, so it cannot outlive it: every
    /// path that ends a hold — the engine landing, a failed phase, an abandoned reload, the
    /// watchdog — ends the flight too. A PREVIEW is the exception (the finger is still down,
    /// nothing has been dispatched): it stays, with nothing left under it for a cancel to hand
    /// back. `beginExit()` and `stop()` clear that one too.
    func releaseSeekHold() {
        switch flight?.progress {
        case .committed, .landing: flight = nil
        case .previewing(.some): flight?.progress = .previewing(over: nil)
        case .previewing(.none), nil: break
        }
    }

    /// Ends a hold whose target no stream will play: the bar, the lock screen and the resume
    /// point go back to where the picture stayed. A hold on a seek the engine already took
    /// stands, landed or not: the old stream resumes on its way there, and its own beat ends it.
    func handBackSeekHold() {
        if let hold = flight?.hold, hold.target == seekInEngine { return }
        if let flight, flight.hold != nil, flight.stage != .landing {
            lastPosition = flight.played
            currentPosition = flight.played
            showOnLockScreen(position: flight.played, duration: currentDuration, playing: engineShouldPlay)
        }
        releaseSeekHold()
    }

    /// Cancellation is the whole supersession story: every restart cancels the standing task,
    /// and a cancelled task declines after its wait whether or not the sleep cut that
    /// wait short. Only a wait that RAN OUT ends the hold: a wait that threw, for cancellation
    /// or anything else, is not a budget that was spent.
    func armSeekHoldWatchdog() {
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

    func nextFlightID() -> UInt64 {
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
    func outsideEmptyStretches(_ target: CMTime) -> CMTime {
        EmptyStretchLanding.landing(
            seekingTo: CMTimeGetSeconds(target), from: CMTimeGetSeconds(concretePosition),
            in: emptyStretches, duration: CMTimeGetSeconds(currentDuration)
        ).map { CMTime(seconds: $0, preferredTimescale: 600) } ?? target
    }

    /// Playback at `position` has run into an empty stretch, which AVPlayer plays through on
    /// the picture before it: seek to the stretch's end instead. `position` is one the engine
    /// observed: its clock still reads the stretch while the seek out of it is landing.
    func skipEmptyStretch(at position: CMTime) {
        guard let end = EmptyStretchLanding.landing(
            seekingTo: CMTimeGetSeconds(position), from: CMTimeGetSeconds(position),
            in: emptyStretches, duration: CMTimeGetSeconds(currentDuration))
        else { return }
        // The engine's seek returns when it has landed, and its beats are how it lands.
        Task { await commitSeek(to: CMTime(seconds: end, preferredTimescale: 600)) }
    }
}
