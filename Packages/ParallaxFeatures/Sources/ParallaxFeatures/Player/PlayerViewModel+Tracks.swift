import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

extension PlayerViewModel {
    /// The one road by which a subtitle becomes what's on screen. Off, engine tracks and burn-ins
    /// land as they're applied; a sidecar lands when its renderer goes up.
    func subtitleLanded(_ track: SubtitleTrack?) {
        landedSubtitle = track
        guard let pick = pendingSubtitlePick, pick.track == track else { return }
        pendingSubtitlePick = nil
        trackPreferences.switched(toSubtitles: track)
    }

    /// The selected sidecar didn't land (a cold embedded track the server is still extracting
    /// outlasts the fetch timeout, or its bytes don't parse), so the selection goes back to what
    /// was on screen and the chip is told. The fallback is consumed: a restore that fails too
    /// ends at Off instead of trying again.
    func sidecarFailed(_ document: SubtitleDocument) {
        guard subtitleDocument(for: selectedSubtitleTrack) == document else { return }
        // A burn-in is no fallback: the session a sidecar loads on no longer paints it.
        fallBack(to: landedSubtitle.flatMap { $0.isBurnedIn ? nil : $0 })
    }

    /// The selected subtitle of the file's own cannot be drawn, so the selection goes back to
    /// what was on screen before it was picked, as for a sidecar that failed.
    func fileSubtitleFailed() {
        guard let failed = selectedSubtitleTrack, failed.id.fileStreamIndex != nil else { return }
        fallBack(to: subtitleBeforeFileSubtitle.flatMap { $0 == failed ? nil : $0 })
    }

    func fallBack(to fallback: SubtitleTrack?) {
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
            trackPreferences.switched(toAudio: track)
        }
    }

    /// Optimistically adopt an audio target and hand it to the reload queue — the mirror of
    /// `queueSubtitleReload`, and the one road every transcode audio pick takes.
    func queueAudioReload(to track: AudioTrack) async {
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
        // session the reload is bringing up, which is what `pendingReload` buys. Off goes
        // through: it asks nothing of the stream being opened.
        guard !isStartingPlayback || track == nil else { return }
        // Re-picking the row already checked is a no-op on every road below — a re-resolve
        // and reload for a stream already playing, or a re-fetch of the overlay already up.
        // Above the mid-reload road, not inside it: a re-tap during a reload used to spend a
        // whole extra reload arriving where the pick already was. (A failed switch restores
        // `selectedSubtitleTrack` to the fallback first, so the scrim's retry still passes.)
        // Off is the one pick whose checkmark can lie: a transcode resolved with NO subtitle
        // index shows Off checked while the server was left to choose, so an explicit Off
        // there is real intent — it pins the `-1` sentinel the next reload must carry. A film
        // played as the file shows it checked until its tracks are known and the settings choose.
        let offIsUnpinned = track == nil
            && (resolved?.method == .transcode ? currentSubtitleStreamIndex != -1 : !didApplyPreferredTracks)
        guard track != selectedSubtitleTrack || offIsUnpinned else { return }
        didPickSubtitle = true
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
            pendingSubtitlePick = SubtitlePick(track: track)
            await activateFileSubtitle(track, stored)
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
    func queueSubtitleReload(to target: SubtitleTrack?) async {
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
    func activateSidecarSubtitle(_ track: SubtitleTrack, index: Int) async {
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

    /// Activate a text subtitle stored in the played file, which the app draws. The engine's own
    /// goes off first, as for any subtitle the app draws.
    func activateFileSubtitle(_ track: SubtitleTrack, _ stored: FileSubtitle) async {
        let generation = sessionGeneration
        await engine?.setSubtitleTrack(nil)
        guard generation == sessionGeneration else { return }
        selectedSubtitleTrack = track
        subtitleBeforeFileSubtitle = landedSubtitle
        subtitleDisplay.show(stored.lines, languageCode: track.languageCode)
        subtitleLanded(track)
    }

    /// Draws the document `track` names, or nothing when the session has none for it.
    func showSubtitleDocument(of track: SubtitleTrack) {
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
    func restoreSidecarSubtitle(_ track: SubtitleTrack?) {
        guard let track, track.id.jellyfinStreamIndex != nil, !track.isBurnedIn else { return }
        showSubtitleDocument(of: track)
    }

    /// Jellyfin's word for burn-in in the per-stream delivery method it reports back
    /// on every resolve. Compared case-insensitively — it's a wire enum name, not a
    /// value we control.
    static let burnInDeliveryMethod = "encode"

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

    // MARK: - The tracks a video opens on

    /// The subtitle a transcode opens on: what the Playback settings ask for, else the default
    /// Jellyfin folded the account's own preferences into. The audio is baked into the stream
    /// (see `openingSelection`). Text subs only:
    /// burn-in is opt-in, so a PGS/VobSub default (however the server picked it)
    /// is never auto-applied — that would silently force a re-encode (and
    /// possibly HDR→SDR) on first play with no user action. The user can still
    /// pick it explicitly from the menu.
    func applyTranscodeDefaultSubtitle(from resolved: ResolvedPlayback) async {
        if trackPreferences.settings.subtitles == .off {
            currentSubtitleStreamIndex = Self.subtitleIndex(of: nil)
            return
        }
        guard let track = trackPreferences.settings.subtitleTrack(among: availableSubtitleTracks)
                ?? availableSubtitleTracks.first(where: {
                    $0.id == resolved.defaultSubtitleStreamIndex.map(TrackID.jellyfinStream) && !$0.isBurnedIn
                }),
              let index = track.id.jellyfinStreamIndex
        else { return }
        await activateSidecarSubtitle(track, index: index)
    }

    /// What to ask the server for instead of what it `offered` for a first play, or nil when the
    /// offer already is what the Playback settings ask for. Only a transcode carries its tracks
    /// baked in: the audio one, and an image subtitle the server would paint into the picture.
    static func openingSelection(_ settings: TrackSettings, over offered: ResolvedPlayback) -> StreamSelection? {
        guard offered.method == .transcode else { return nil }
        let audio = PlayerTrackMenus.transcodeAudioTracks(streams: offered.mediaStreams, copied: [], heard: [:])
        let subtitles = offered.mediaStreams.filter { $0.kind == .subtitle }.map(PlayerTrackMenus.subtitleTrack(from:))
        func offers(_ index: Int?) -> (TrackID) -> Bool { { $0 == index.map(TrackID.jellyfinStream) } }

        let offeredAudio = audio.first { offers(offered.defaultAudioStreamIndex)($0.id) }
        let wantedAudio = settings.audioTrack(among: audio).flatMap {
            TrackLanguage.matches($0.languageCode, offeredAudio?.languageCode) ? nil : $0.id.jellyfinStreamIndex
        }
        let wantedSubtitle = settings.subtitles == .off
            ? subtitleIndex(of: nil) : settings.subtitleTrack(among: subtitles)?.id.jellyfinStreamIndex
        let paintsUnwanted = wantedSubtitle != nil
            && subtitles.contains { offers(offered.defaultSubtitleStreamIndex)($0.id) && $0.isBurnedIn }
        guard wantedAudio != nil || paintsUnwanted else { return nil }
        return StreamSelection(
            mediaSourceID: offered.mediaSourceID, audioStreamIndex: wantedAudio, subtitleStreamIndex: wantedSubtitle)
    }

    /// Direct-play analog of `applyTranscodeDefaultSubtitle`, and the whole of it for a file from
    /// a share: every track is delivered, so the ENGINE picks the initial ones by its own rules
    /// (AVKit: system language + accessibility). Re-point it when the Playback settings disagree;
    /// where they ask for nothing, or for a language the video lacks, when the server's
    /// preference-derived defaults do. Neither leaves the engine's pick.
    func applyPreferredTracks() async {
        await applyPreferredAudio()
        guard !didPickSubtitle else { return }
        switch trackPreferences.settings.subtitles {
        case .automatic: await applyServerDefaultSubtitle()
        case .off: await turnOffEngineSubtitle()
        case .language:
            if let track = trackPreferences.settings.subtitleTrack(among: availableSubtitleTracks) {
                await openOnSubtitle(track)
            } else {
                await applyServerDefaultSubtitle()
            }
        }
    }

    private func applyPreferredAudio() async {
        let served = resolved.flatMap { resolved in
            resolved.mediaStreams.first { $0.kind == .audio && $0.index == resolved.defaultAudioStreamIndex }?.language
        }
        // A track the engine can't decode is not a candidate — auto-selecting the
        // preferred language would trade the engine's working pick for silence.
        guard let track = trackPreferences.settings.audioTrack(among: availableAudioTracks)
                ?? availableAudioTracks.first(where: { !$0.isUnsupported && TrackLanguage.matches($0.languageCode, served) }),
              !TrackLanguage.matches(selectedAudioTrack?.languageCode, track.languageCode)
        else { return }
        await engine?.setAudioTrack(track)
        selectedAudioTrack = track
    }

    private func turnOffEngineSubtitle() async {
        guard selectedSubtitleTrack != nil else { return }
        await engine?.setSubtitleTrack(nil)
        selectedSubtitleTrack = nil
        subtitleLanded(nil)
    }

    /// Opens on `track`, unless the engine already picked a full subtitle in its language, as it
    /// does for a viewer whose device asks for SDH.
    private func openOnSubtitle(_ track: SubtitleTrack) async {
        if let picked = selectedSubtitleTrack, !picked.isForced,
           TrackLanguage.isSame(picked.languageCode, track.languageCode) { return }
        if let stored = track.id.fileStreamIndex.flatMap({ fileSubtitles[$0] }) {
            await activateFileSubtitle(track, stored)
        } else if let index = track.id.jellyfinStreamIndex {
            await activateSidecarSubtitle(track, index: index)
        } else {
            await activateEngineSubtitle(track)
        }
    }

    private func applyServerDefaultSubtitle() async {
        // The preference is a STREAM index; the menu is keyed by RENDERER. Go through
        // the join the menu recorded (`subtitleRowIDsByStream`) rather than assuming
        // `.jellyfinStream(index)`: a PGS/VobSub stream the engine can draw carries the
        // ENGINE's id, and matching on the stream id alone silently dropped every such
        // default on the floor.
        guard let index = resolved?.defaultSubtitleStreamIndex,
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
    func activateEngineSubtitle(_ track: SubtitleTrack) async {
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

    /// The picture an authored subtitle is drawn on. Nil when neither the file nor the server
    /// gives the video a size.
    var picture: PictureShape? {
        filePicture ?? resolved?.mediaStreams.first { $0.kind == .video }?.picture
    }

    /// Jellyfin's "no subtitle" sentinel for an Off pick — the wire value `-1`, distinct
    /// from the `nil` that asks the server to choose again.
    static func subtitleIndex(of track: SubtitleTrack?) -> Int {
        track?.id.jellyfinStreamIndex ?? -1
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
    func populateTranscodeMenus(from resolved: ResolvedPlayback, support: AVPlayerSupport) {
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
    func listTranscodeAudio(of resolved: ResolvedPlayback) {
        availableAudioTracks = PlayerTrackMenus.transcodeAudioTracks(
            streams: resolved.mediaStreams, copied: transcodeCopiedAudio, heard: transcodeChannelsHeard)
        if pendingReload.audio == nil {
            selectedAudioTrack = availableAudioTracks.first { $0.id == currentAudioStreamIndex.map(TrackID.jellyfinStream) }
        }
    }
}
