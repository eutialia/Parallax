import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

extension PlayerViewModel {
    /// How an engine-reusing reload ended — drives `settle`'s selection restores and the
    /// failure scrim.
    enum TrackSwitchOutcome {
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

    /// Single-flight drain of `pendingReload`, and the ONLY caller of `reloadTranscode`:
    /// takes whatever is standing, reloads once around it, settles every dimension, then
    /// loops to pick up any pick that landed during the (multi-second) re-buffer, so a pick
    /// made mid-reload costs exactly one more re-resolve. A seek left standing with no pick
    /// beside it is an in-stream seek on the session the last reload opened.
    ///
    /// Re-entrant callers return immediately: `reloadInFlight` says a loop is already
    /// running, and it will see what they merged.
    func drainPendingReloads() async {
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

    /// The ONE place a reload's outcome is answered, per dimension. Everything the old
    /// `selectAudioTrack` switch and `reloadSubtitleTranscode` switch did lives here, which
    /// is what lets a merged reload settle an audio pick and a subtitle pick from one result.
    func settle(_ intent: PendingReload, _ outcome: TrackSwitchOutcome) async {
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
    func landed(_ change: PendingReload.SubtitleChange) -> PendingReload.SubtitleChange {
        let declined = change.pick.map { $0.isBurnedIn && !serverBurnsInSubtitle(at: Self.subtitleIndex(of: $0)) } ?? false
        return PendingReload.SubtitleChange(
            pick: change.pick, previous: declined ? change.previous : change.pick, reportOnLand: change.reportOnLand)
    }

    func restoreSelections(audio: PendingReload.AudioChange?, subtitle: PendingReload.SubtitleChange?) {
        if let audio { selectedAudioTrack = audio.previous }
        if let subtitle {
            selectedSubtitleTrack = subtitle.previous
            restoreSidecarSubtitle(subtitle.previous)
        }
    }

    /// What a LANDED reload owes the subtitle it was built around.
    func settleSubtitle(_ change: PendingReload.SubtitleChange) async {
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
    func reloadTranscode(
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
    func performTranscodeReload(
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
            surface = .loading(.reload(intent, picture: showsPicture))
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
    func fallBackAfterFailedSwitch(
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
}
