import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

extension PlayerViewModel {
    /// Seek just past the active intro/recap and keep playing.
    public func skipActiveSegment() async {
        guard let segment = activeSegment, segment.kind.playerAction == .skip else { return }
        // Same commit path as the chapter jump: transport-preserving (a reload's
        // force-resume is re-paused) and it arms the seek hold, so the bar shows the skip
        // destination instead of the intro's clock while the seek re-buffers.
        await commitSeek(to: CMTime(seconds: segment.endSeconds, preferredTimescale: 600))
    }

    /// Play the next video in the list now (the outro button, or the prev/next transport).
    public func playNext() async {
        guard let next = nextInList else { return }
        await play(next)
    }

    /// Play the previous video in the list now (the prev transport button).
    public func playPrevious() async {
        guard let previous = previousInList else { return }
        await play(previous)
    }

    /// Plays `entry` in this player in place of the video playing now.
    public func play(_ entry: PlaylistEntry) async {
        switch entry {
        case .episode(let episode): await replacePlayback(with: .itemID(episode.id, fromBeginning: false))
        case .video(let video): await replacePlayback(with: .file(video))
        }
    }

    /// Whether a natural end-of-video should roll into the next video: one exists and the player
    /// is neither exiting nor already torn down. Read synchronously at `.ended` to capture the
    /// advance target and raise the loading veil before the paused scrim can flash.
    var canAutoAdvance: Bool { !isExiting && nextInList != nil }

    /// Tears the current session down (closes the encode job, clears the per-session fences) and
    /// starts `start` clean on this same player surface: another video, or the same one again on
    /// Try Again. A switch chosen while a start is still opening ends that open and plays the
    /// newest instead.
    func replacePlayback(with start: PlaybackStart, origin: OpenOrigin = .advance) async {
        guard !isClosed else { return }
        if switching != nil {
            queuedSwitch = start
            replaying?.cancel()
            await stop()
            return
        }
        var next: (start: PlaybackStart, origin: OpenOrigin)? = (start, origin)
        while let (start, origin) = next, !isClosed {
            switching = start
            // One task, which `close()` can cancel and join, so no start outlives the player.
            let opening = Task {
                guard await resetForReplay() else { return }
                diagnostics.armOpen(origin: origin)
                await begin(start)
            }
            replaying = opening
            await opening.value
            replaying = nil
            next = queuedSwitch.map { ($0, .advance) }
            queuedSwitch = nil
        }
        switching = nil
    }

    /// Runs the start `start` describes.
    func begin(_ start: PlaybackStart) async {
        switch start {
        case .file(let item): await self.start(file: item)
        case .item(let item, let fromBeginning): await self.start(item: item, fromBeginning: fromBeginning)
        case .itemID(let id, let fromBeginning): await self.start(itemID: id, fromBeginning: fromBeginning)
        }
    }

    /// Direct-play entry: fetch the item's detail, then play. The frosted reload
    /// cover stays up through the fetch (phase == .loading), so there's no separate
    /// spinner. Used when a screen has only the item id (an episode tapped in Home /
    /// Search / a library / a season list) — no detail screen in between.
    /// `fromBeginning` — see `start(item:fromBeginning:)`; threaded through once the
    /// detail fetch lands.
    /// Holds a speculative `PlaybackInfo` resolve started in parallel with `ItemDetail`, plus
    /// any speculative `HLSResumeWarmer` task launched as soon as a resumed transcode resolves.
    /// Cancelling the handle tears down both tasks cleanly on mismatch, error, or exit.
    @MainActor
    final class PrefetchedResolve {
        private var task: Task<(ResolvedPlayback, DeviceCapabilities), any Error>!
        private(set) var warmTask: Task<Void, Never>?
        private var cancelled = false

        init(
            warmTranscode: @escaping @Sendable (URL, Double) async -> Void,
            resolve: @escaping @MainActor () async throws -> (ResolvedPlayback, DeviceCapabilities)
        ) {
            self.task = Task { @MainActor [weak self] in
                let result = try await resolve()
                if let self, !self.cancelled {
                    let resolved = result.0
                    if resolved.method == .transcode,
                       let startTime = resolved.startTime {
                        let seconds = CMTimeGetSeconds(startTime)
                        if seconds.isFinite, seconds > 0 {
                            self.warmTask = Task { await warmTranscode(resolved.url, seconds) }
                        }
                    }
                }
                return result
            }
        }

        var value: (ResolvedPlayback, DeviceCapabilities) {
            get async throws {
                try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    Task { @MainActor [weak self] in self?.cancel() }
                }
            }
        }

        func cancel() {
            cancelled = true
            task.cancel()
            warmTask?.cancel()
            warmTask = nil
        }
    }

    func start(
        itemID: ItemID,
        fromBeginning: Bool = false,
        resumeHint: PlaybackPresenter.Request.ResumeHint = .unknown
    ) async {
        guard !isClosed else { return }
        let generation = sessionGeneration
        claimStart(generation, cold: false)
        diagnostics.armOpen()
        coverLoading()
        currentStart = .itemID(itemID, fromBeginning: fromBeginning)
        var audioActivation: Task<Void, any Error>?
        do {
            guard let server else { throw AppError.playback(.unsupportedFormat(reason: nil)) }
            let expectedStartTime: CMTime?? = if fromBeginning {
                .some(nil)
            } else if case .known(let ticks, let runtime) = resumeHint {
                .some(ResumePolicy.resumeStartTime(positionTicks: ticks, runtime: runtime))
            } else {
                nil
            }
            var prefetchedResolve: PrefetchedResolve?
            if let expectedStart = expectedStartTime {
                // Overlap audio session activation with ItemDetail, PlaybackInfo, and speculative
                // warm-up when the caller already holds a known item or explicit restart intent.
                // Bare unknown item IDs wait for ItemDetail so a missing title never activates audio.
                audioActivation = Task { @MainActor in
                    try await self.activateAudioSession()
                }
                let builder = deviceProfileBuilder
                let diagnostics = diagnostics
                let settings = trackPreferences.settings
                prefetchedResolve = PrefetchedResolve(warmTranscode: warmTranscode) {
                    let caps = await builder.build()
                    let resolved = try await diagnostics.timingResolve(route: { .jellyfin($0.method) }) { [server] in
                        try await Self.resolveOpening(itemID, on: server, caps, expectedStart, settings)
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
                audioActivation?.cancel()
                if let audioActivation {
                    _ = try? await audioActivation.value
                }
                throw error
            }
            // Verify the fresh server detail agrees with the card's resume hint. If another
            // device moved the resume point since the card loaded, discard the speculative
            // resolve (and any speculative HLS warm-up it started) so `start(item:)` negotiates
            // with the authoritative startTime.
            if let expectedStart = expectedStartTime {
                let actualStart: CMTime? = if fromBeginning {
                    nil
                } else {
                    switch detail {
                    case .movie(let d):
                        ResumePolicy.resumeStartTime(positionTicks: d.movie.userData.playbackPositionTicks, runtime: d.movie.runtime)
                    case .episode(let d):
                        ResumePolicy.resumeStartTime(positionTicks: d.episode.userData.playbackPositionTicks, runtime: d.episode.runtime)
                    case .series, .season:
                        nil
                    }
                }
                if actualStart != expectedStart {
                    prefetchedResolve?.cancel()
                    prefetchedResolve = nil
                }
            }
            await start(
                item: detail,
                fromBeginning: fromBeginning,
                audioActivation: audioActivation,
                prefetchedResolve: prefetchedResolve,
                generation: generation
            )
        } catch {
            guard isNewestStart(generation) else {
                if isClosed, audioActivation != nil { await audioSession.deactivate() }
                return
            }
            switch error {
            case is CancellationError:
                // Exit raced the detail fetch — the view is gone; nothing to surface.
                break
            case let error as AppError:
                failStart(error, generation: generation)
            default:
                Log.playback.error("item detail fetch failed: \(error.networkDiagnostic)")
                failStart(.unexpected("couldn’t load item", underlying: AnySendableError(error)), generation: generation)
            }
            if audioActivation != nil {
                await audioSession.deactivate()
            }
        }
    }

    /// `fromBeginning`: the context menu's explicit "Play from Beginning" — true
    /// starts at 0:00 regardless of any saved resume position. Defaulted so every
    /// existing tap-to-resume call site is unaffected. It threads into `startTime`,
    /// which every method resumes by SEEKING client-side on `.ready` (see
    /// `PlayerAssetFactory.asset(for:)`), so a restart is simply a nil start time.
    func start(item: ItemDetail, fromBeginning: Bool = false) async {
        await start(
            item: item,
            fromBeginning: fromBeginning,
            audioActivation: nil,
            prefetchedResolve: nil,
            generation: sessionGeneration
        )
    }

    func start(
        item: ItemDetail,
        fromBeginning: Bool,
        audioActivation: Task<Void, any Error>?,
        prefetchedResolve: PrefetchedResolve?,
        generation: Int
    ) async {
        guard !isClosed else {
            prefetchedResolve?.cancel()
            audioActivation?.cancel()
            if let audioActivation {
                _ = try? await audioActivation.value
                await audioSession.deactivate()
            }
            return
        }
        diagnostics.armOpen()
        claimStart(generation, cold: true)
        defer { endColdStart(generation) }
        coverLoading()
        didApplyPreferredTracks = false
        didPickSubtitle = false
        currentStart = .item(item, fromBeginning: fromBeginning)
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
            seriesName = d.episode.seriesName
            seasonNumber = d.episode.parentIndexNumber
        case .series, .season:
            prefetchedResolve?.cancel()
            audioActivation?.cancel()
            failStart(.playback(.unsupportedFormat(reason: nil)), generation: generation)
            if let audioActivation {
                _ = try? await audioActivation.value
                if isNewestStart(generation) || isClosed {
                    await audioSession.deactivate()
                }
            }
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
                activateAudio: audioActivation == nil,
                audioActivation: audioActivation,
                prefetchedResolve: prefetchedResolve,
                generation: generation
            )
        } catch {
            // A start a replay superseded unwinds nothing: the audio session and the phase
            // belong to the start that replaced it, which has activated the one and set the other.
            // If the player is already closing, still deactivate so `close()` can never hang.
            guard isNewestStart(generation) else {
                if isClosed { await audioSession.deactivate() }
                return
            }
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

    func activateAudioSession() async throws {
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

    func cancelTranscodeWarmup() {
        transcodeWarmTask?.cancel()
        transcodeWarmTask = nil
    }

    func warmResumedTranscode(
        for resolved: ResolvedPlayback,
        existing: Task<Void, Never>? = nil,
        generation: Int
    ) async throws {
        cancelTranscodeWarmup()
        do {
            try checkStillActive(generation: generation)
        } catch {
            existing?.cancel()
            throw error
        }
        guard resolved.method == .transcode,
              let startTime = resolved.startTime
        else { return }
        let seconds = CMTimeGetSeconds(startTime)
        guard seconds.isFinite, seconds > 0 else { return }
        let task: Task<Void, Never>
        if let existing {
            task = existing
        } else {
            let warm = warmTranscode
            let url = resolved.url
            task = Task { await warm(url, seconds) }
        }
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
    func start(file video: Item) async {
        guard !isClosed, let shareFolder else { return }
        let generation = sessionGeneration
        claimStart(generation, cold: false)
        diagnostics.armOpen()
        coverLoading()
        currentStart = .file(video)
        videosAtStart = listedVideos
        playingVideo = video
        do {
            async let audioActivation: Void = activateAudioSession()
            let item: FilePlaybackItem
            do {
                item = try await diagnostics.timingResolve(route: { _ in .smb }) { try await shareFolder.open(video) }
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
                failStart(.unexpected("couldn’t load file", underlying: AnySendableError(error)), generation: generation)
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

    func start(fileItem: FilePlaybackItem, audioActivated: Bool, generation: Int) async {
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
        didApplyPreferredTracks = false
        didPickSubtitle = false
        fileDelivery = (fileItem.delivery, fileItem.bridgeActivity)
        fileChapters = fileItem.chapters
        filePicture = fileItem.picture
        if let bucket = fileItem.previewBucket, let frame = fileItem.previewFrame {
            scrubPreviews.configureFile(
                aspectRatio: fileItem.picture?.aspectRatio ?? (16.0 / 9.0),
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
        fileSession = FileSessionState(resumeKey: fileItem.resumeKey, keepResumeFrame: fileItem.keepResumeFrame)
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

    /// Resolve + load + play. Shared by first play (`start`) and a transcode
    /// track switch (`drainPendingReloads`). On the transcode path the menus
    /// are sourced from the server's full track list, since the HLS manifest
    /// only carries the single chosen rendition.
    func beginPlayback(
        item: ItemDetail,
        startTime: CMTime?,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        reusingEngine: Bool = false,
        activateAudio: Bool = false,
        audioActivation: Task<Void, any Error>? = nil,
        prefetchedResolve: PrefetchedResolve? = nil,
        superseding: PlaybackSessionID? = nil,
        generation: Int
    ) async throws {
        do {
            try checkStillActive(generation: generation)
        } catch {
            prefetchedResolve?.cancel()
            audioActivation?.cancel()
            if let audioActivation { _ = try? await audioActivation.value }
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
                    return try await prefetchedResolve.value
                }
                let builtCaps = await self.deviceProfileBuilder.build()
                let settings = self.trackPreferences.settings
                let negotiated = try await self.diagnostics.timingResolve(route: { .jellyfin($0.method) }) { [server = self.server] in
                    try await Self.resolveOpening(item.id, on: server, builtCaps, startTime, settings)
                }
                return (negotiated, builtCaps)
            }
            if let audioActivation {
                do {
                    (resolved, caps) = try await resolveStream()
                } catch {
                    prefetchedResolve?.cancel()
                    audioActivation.cancel()
                    try await audioActivation.value
                    throw error
                }
                do {
                    try await audioActivation.value
                } catch {
                    prefetchedResolve?.cancel()
                    throw error
                }
            } else if activateAudio {
                async let localAudioActivation: Void = activateAudioSession()
                do {
                    (resolved, caps) = try await resolveStream()
                } catch {
                    prefetchedResolve?.cancel()
                    try await localAudioActivation
                    throw error
                }
                try await localAudioActivation
            } else {
                (resolved, caps) = try await resolveStream()
            }
        }
        // The critical fence: resolve is the long network call, so this is where an
        // exit-during-loading usually lands. Bail BEFORE building an engine.
        do {
            try checkStillActive(generation: generation)
        } catch {
            prefetchedResolve?.cancel()
            throw error
        }
        self.resolved = resolved
        if let server {
            let itemID = item.id
            let sourceID = resolved.mediaSourceID
            let sets = item.trickplay[sourceID] ?? []
            scrubPreviews.configureJellyfin(itemID: itemID, mediaSourceID: sourceID, sets: sets) { width, index in
                try await server.images.trickplayTileData(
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
        try await warmResumedTranscode(
            for: resolved,
            existing: prefetchedResolve?.warmTask,
            generation: generation
        )

        let linkSnapshot = server.map { $0.linkQuality.snapshot(for: $0.session.id.rawValue) } ?? nil
        let asset = PlayerAssetFactory.asset(
            for: resolved,
            httpUserAgent: httpUserAgent,
            linkQuality: linkSnapshot
        )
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
    func streamSelection(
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

    /// The server's negotiation for `id`. The selection is nil on first play (the server's
    /// default) and carries the user's picks when a track is switched on a transcode.
    private nonisolated static func resolve(
        _ id: ItemID, on server: JellyfinPlayback?, _ caps: DeviceCapabilities, _ startTime: CMTime?, _ selection: StreamSelection?
    ) async throws -> ResolvedPlayback {
        guard let server else { throw AppError.playback(.unsupportedFormat(reason: nil)) }
        return try await server.info.resolve(item: id, capabilities: caps, startTime: startTime, selection: selection)
    }

    /// The negotiation for a first play. The server offers a stream around its own default tracks;
    /// when the Playback settings want others baked in, it is asked again for those.
    private nonisolated static func resolveOpening(
        _ id: ItemID, on server: JellyfinPlayback?, _ caps: DeviceCapabilities, _ startTime: CMTime?, _ settings: TrackSettings
    ) async throws -> ResolvedPlayback {
        let offered = try await resolve(id, on: server, caps, startTime, nil)
        guard let selection = await openingSelection(settings, over: offered) else { return offered }
        return try await resolve(id, on: server, caps, startTime, selection)
    }

    /// Races `operation` against a deadline on `clock`; a miss throws
    /// `.network(.timedOut)` (the standard "server took too long" surface) and
    /// cancels the operation. The bound is COOPERATIVE: the task group awaits the
    /// cancelled loser on exit, so an operation that ignores cancellation delays the
    /// timeout until it unblocks — fine for the URLSession-backed resolve (cancellation-
    /// aware end to end), but don't reach for this around uncancellable work.
    static func withDeadline<T: Sendable>(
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
    func loadAndPlay(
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
            let bufferLabel = asset.preferredStartupBufferSeconds.map { String(format: "%.2fs", $0) } ?? "default"
            Log.playback.info(
                """
                playback session \(superseding?.description ?? self.activeSession?.id.description ?? "none", privacy: .public) → \
                \(opened.description, privacy: .public) \
                origin=\(isFreshSession ? "fresh" : "reload", privacy: .public) \
                engine=\(rebuilt ? "rebuilt" : "reused", privacy: .public) \
                at=\(CMTimeGetSeconds(asset.startTime ?? .zero), format: .fixed(precision: 1), privacy: .public)s \
                buf=\(bufferLabel, privacy: .public) \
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
        // A freshly-built engine starts at 1.0×. Set before `play()`, so the start itself is at the
        // chosen speed.
        if playbackRate != 1 { await engine.setRate(playbackRate) }
        if presentationHasSettled {
            // Stopwatch anchor: recorded at dispatch with the engine that will play, consumed by
            // this session's first `.playing` beat in `handle(_:)` — see `startupMillis`.
            diagnostics.armStartupClock()
            await engine.play()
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
}
