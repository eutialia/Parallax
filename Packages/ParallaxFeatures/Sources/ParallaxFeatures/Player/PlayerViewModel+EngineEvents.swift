import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

extension PlayerViewModel {
    // MARK: - Private

    /// Consumes `engine`'s beats until its stream finishes or this subscription is
    /// replaced — and replacing ENDS the outgoing one first. An orphaned consumer only
    /// stops when the OLD engine's stream finishes, which is teardown's job, so leaving
    /// it standing is what keeps a replaced engine retained and beating.
    func subscribe(to engine: any PlaybackEngine) {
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
    func handle(_ beat: PlaybackBeat, from engine: any PlaybackEngine) async {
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
    func publish(position: CMTime, provenance: PositionProvenance) {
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
    func clearsStall(_ provenance: PositionProvenance, firstAfterReload: Bool) -> Bool {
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
    func noteLiveBeat(framesMoving: Bool) -> Bool {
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
    func reportLiveBeat(position: CMTime, isPaused: Bool, opensSession: Bool) async {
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
    func handle(_ state: PlaybackState) async {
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

    static func map(_ error: PlaybackError) -> AppError {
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
