import CoreMedia
import Foundation
import Observation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

extension PlayerViewModel {
    /// Invokes + clears the SMB bridge cleanup exactly once. Nil'ing before the await makes it
    /// idempotent against the racing `stop()`/`tearDownEngine()` sites; a no-op on Jellyfin.
    func tearDownSMBBridge() async {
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
    func saveSMBResumeThrottled() {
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
    /// terminal write the teardown makes next can't be outrun by a stale one. Idempotent: a nil session is a no-op. The caller captures the id
    /// it needs FIRST, since this clears it. (The SMB bridge cleanup is separate — see
    /// `tearDownSMBBridge`; it's torn down after engine teardown, not with the session.)
    func clearSMBSession() async {
        guard let session = fileSession else { return }
        fileSession = nil
        await session.resumeSaveTask?.value
    }

    /// Cancels the engine's state subscription and tears the engine down, clearing
    /// the reference. The teardown with no session report and no UI reset: a load failure's,
    /// and the first half of `stop()`'s. Idempotent vs a racing `stop()`.
    func tearDownEngine() async {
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

    /// Bails the start path when the player is exiting (`beginExit()`/`stop()`) or
    /// the hosting `.task` was cancelled (the view disappeared mid-load). Checked
    /// after every await between "play tapped" and "engine playing" so a slow
    /// resolve can never start audio after the player is gone.
    func checkStillActive() throws {
        if isExiting { throw CancellationError() }
        try Task.checkCancellation()
    }

    /// The same fence for work that belongs to ONE session: a load parked across a
    /// `resetForReplay` (retry, auto-advance) finds the exit fence disarmed again, so
    /// `isExiting` alone would let it wake up and play the previous item into the session
    /// that replaced it. Aborting exactly like an exit is what the callers already handle.
    func checkStillActive(generation: Int) throws {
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

    func announce(_ words: String) {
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

    func tearDownSession() async {
        cancelTranscodeWarmup()
        seekCommits.cancel()
        // Final local-resume write for SMB sessions — no throttle, and BEFORE teardown
        // zeroes currentPosition. A film that played to its end is marked finished. Otherwise the
        // store's own rules turn a <5s position into a clear and a ≥95%-of-known-duration one into
        // finished. Skipped at exactly zero: a session that never
        // produced a beat (failed load, exit during resolve) must not wipe the stored
        // resume it was about to honor — the Jellyfin analog of reportStoppedIfNeeded's
        // open-session gate. Nil after: the session is over.
        var resumeFrame: (position: Double, keep: @Sendable (Double) async -> Void)?
        if let session = fileSession {
            // Captured before clearing: the terminal write below needs the key.
            let resumeKey = session.resumeKey
            // Clears the session (id + throttle clock) and awaits a stale throttled
            // save so it can't outrun this terminal write.
            await clearSMBSession()
            if session.playedToEnd {
                await fileResumeStore.finish(resumeKey)
            } else if CMTimeGetSeconds(currentPosition) > 0 {
                let saved = await fileResumeStore.save(
                    position: currentPosition,
                    duration: hasKnownDuration ? currentDuration : nil,
                    for: resumeKey
                )
                resumeFrame = saved?.resumePosition.map { ($0, session.keepResumeFrame) }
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
        // After the engine has let go of the link and before the delivery stops: the frame is
        // read through the delivery.
        if let resumeFrame { await resumeFrame.keep(resumeFrame.position) }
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
    func replay(origin: OpenOrigin, _ start: @escaping () async -> Void) async {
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
    func resetForReplay() async -> Bool {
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
}
