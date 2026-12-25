import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

extension AppModel {
    /// The player's whole session, for as long as the calling task lives: builds the player for
    /// a presenter request, starts playback, closes the presenter when playback completes with
    /// nowhere to advance, and closes the model when the task is cancelled, whoever closed the
    /// player. Returns once the model has stopped, and only then counts the session as ended.
    /// `install` receives the model before playback starts, so the view renders the loading
    /// phase from the first beat. A request dismissed while the player was being built never
    /// starts.
    public func runPlayer(
        for request: PlaybackPresenter.Request,
        install: (PlayerViewModel) -> Void
    ) async {
        let hold = playback.holdDevice()
        defer { playback.releaseDevice(hold) }
        let vm = switch request.target {
        case .file(_, let ref, let folder):
            makeFilePlayer(ref: ref, folder: folder)
        case .detail(_, let session), .itemID(_, let session, _, _):
            await makeJellyfinPlayer(session: session)
        }
        guard !Task.isCancelled, playback.request?.id == request.id else { return }
        // The dismissals that never reach the player's own close button (the tvOS cover
        // dismissing itself, a server switch, the debug lab) still fence and end audio instead of
        // playing on through the slide-out. Weak: the presenter outlives every session.
        playback.setExitHandler(for: request.id) { [weak vm] in vm?.beginExit() }
        playback.whenPresentationSettles(for: request.id) { [weak vm] in vm?.presentationSettled() }
        install(vm)
        switch request.target {
        case .file(let item, _, _):
            await vm.start(file: item)
        case .detail(let detail, _):
            await vm.start(item: detail)
        case .itemID(let itemID, _, let fromBeginning, let resumeHint):
            await vm.start(itemID: itemID, fromBeginning: fromBeginning, resumeHint: resumeHint)
        }
        // A movie or a series finale that played to its end closes the player, the same way
        // the Close chevron does; episodes auto-advance instead and never complete. The
        // session then lives on until the host unmounts the player.
        for await done in Observations({ vm.playbackDidComplete }) where done && playback.request?.id == request.id {
            playback.dismiss()
        }
        await vm.close(releasingDevice: { [weak playback] in playback?.releaseDevice(hold) })
        endedPlayerSessions += 1
    }

    /// A server-less player reporting to no one, which resolves the file under the veil. Its list
    /// is the videos of `folder` as last listed, so a new listing reaches it.
    private func makeFilePlayer(ref: FileServerRef, folder: FileBrowsePath?) -> PlayerViewModel {
        // Sidecar subtitles are named by a `ShareFileURL` (the local server serves only the video
        // file), which an HTTP fetch can't open: they go through the resolver, which keeps the
        // Keychain out of the player, and everything else over HTTP.
        let resolver = services.filePlaybackResolver
        let session = services.urlSession
        return PlayerViewModel(
            deviceProfileBuilder: services.deviceProfileBuilder,
            clock: clock,
            server: nil,
            engineFactory: services.playbackEngineFactory,
            audioSession: services.audioSession,
            nowPlaying: services.makeNowPlaying(),
            subtitleFetch: { [clock] url in
                if url.scheme == ShareFileURL.scheme {
                    return await resolver.subtitleData(for: url, ref: ref).map(SubtitleFetchOutcome.data) ?? .rejected
                }
                return await Self.fetchSubtitle(url, over: session, clock: clock)
            },
            fileResumeStore: services.fileResumeStore,
            trackPreferences: trackPreferences,
            shareFolder: PlayerViewModel.ShareFolder(
                videos: { [listings = folderListings] in folder.flatMap { listings.listing(of: $0)?.media } ?? [] },
                open: { [listings = folderListings] video in
                    let entries = folder.flatMap { listings.listing(of: $0)?.entries }
                    return try await resolver.resolve(video, ref: ref, directoryEntries: entries)
                },
                hadNeighbours: (folder.flatMap { folderListings.listing(of: $0)?.media.count } ?? 0) > 1,
                relist: { [weak self] in self?.folderLevel(folder)?.refresh() },
                tile: { [weak self] video in await self?.folderLevel(folder)?.tile(for: video) ?? FileTile(listed: video) }
            ),
            openLog: services.diagnosticsLog.channel(category: "PlayerOpen")
        )
    }

    /// The folder screen showing `folder`, which stays mounted under the player.
    private func folderLevel(_ folder: FileBrowsePath?) -> FileBrowseViewModel? {
        guard let folder else { return nil }
        return fileLevels.compactMap(\.level).first { $0.path == folder }
    }

    /// The per-session factories (playback info, library repo) are resolved here, once the
    /// session exists, so nothing captures them before.
    private func makeJellyfinPlayer(
        session: Session
    ) async -> PlayerViewModel {
        async let info = services.playbackInfoFactory(session)
        async let repo = services.jellyfinLibraryRepoFactory(session)
        let urlSession = services.urlSession
        let warmer = services.hlsResumeWarmer
        return PlayerViewModel(
            deviceProfileBuilder: services.deviceProfileBuilder,
            clock: clock,
            server: JellyfinPlayback(
                info: await info,
                library: await repo,
                images: services.imagePipelineFactory,
                linkQuality: services.linkQuality,
                session: session
            ),
            engineFactory: services.playbackEngineFactory,
            audioSession: services.audioSession,
            nowPlaying: services.makeNowPlaying(),
            subtitleFetch: { [clock] in await Self.fetchSubtitle($0, over: urlSession, clock: clock) },
            warmTranscode: { url, seconds in await warmer.warm(masterURL: url, at: seconds) },
            httpUserAgent: services.hlsUserAgent,
            fileResumeStore: services.fileResumeStore,
            trackPreferences: trackPreferences,
            openLog: services.diagnosticsLog.channel(category: "PlayerOpen")
        )
    }

    /// Seconds a subtitle request waits for an answer before the pick rolls back. Jellyfin sends
    /// nothing while it extracts an embedded track and keeps extracting after the client gives up,
    /// so a short wait costs nothing: a later pick is served from its cache.
    private nonisolated static let subtitleFetchTimeout: TimeInterval = 5

    /// URLSession does not throw on HTTP 4xx/5xx — it returns the error body. Without the status
    /// guard a server-side conversion failure hands back HTML/JSON "subtitles" and the ass→VTT
    /// fallback never fires.
    private nonisolated static func fetchSubtitle(
        _ url: URL, over session: URLSession, clock: any Clock<Duration>
    ) async -> SubtitleFetchOutcome {
        let elapsed = clock.stopwatch()
        // `…/Subtitles/{index}/…` on Jellyfin; the URL itself carries the token, so it stays out.
        let track = url.pathComponents.drop { $0 != "Subtitles" }.dropFirst().first ?? "?"
        let data: Data
        let response: URLResponse
        do {
            let request = URLRequest(url: url, timeoutInterval: subtitleFetchTimeout)
            (data, response) = try await session.data(for: request)
        } catch {
            let code = (error as? URLError)?.code
            guard code != .cancelled else { return .rejected }
            Log.playback.error("subtitle fetch failed: track=\(track, privacy: .public) URLError=\(code?.rawValue ?? 0) after \(elapsed(), privacy: .public)")
            return code == .timedOut ? .notReady : .rejected
        }
        let status = (response as? HTTPURLResponse)?.statusCode
        guard !data.isEmpty, status.map({ (200..<300).contains($0) }) ?? true else {
            Log.playback.error("subtitle fetch failed: track=\(track, privacy: .public) status=\(status ?? 0) bytes=\(data.count) after \(elapsed(), privacy: .public)")
            return .rejected
        }
        return .data(data)
    }
}

extension PlaybackPresenter.Request.Target {
    /// Whether the source this player was opened from is still configured as it was: the same
    /// Jellyfin session (same server, same token, since the player's repos carry it) or the same
    /// file server.
    func isLive(sessions: [Session], servers: [PersistedServer]) -> Bool {
        switch self {
        case .detail(_, let session), .itemID(_, let session, _, _):
            sessions.contains { $0.id == session.id && $0.accessToken == session.accessToken }
        case .file(_, let ref, _):
            servers.contains { $0.id == ref.id }
        }
    }
}

extension ItemDetail {
    /// The artwork the scrub bar's accent is derived from. The poster for a movie; for an
    /// episode the still first, falling back through season to series art — the same
    /// `stillFirstImageRef` ladder the shelves and detail pages already show, so the bar's hue
    /// matches the picture the user pressed Play on. Series/season never play.
    nonisolated var accentImageRef: ImageRef? {
        switch self {
        case .movie(let detail): detail.movie.imageRef(.primary)
        case .episode(let detail): detail.episode.stillFirstImageRef
        case .series, .season: nil
        }
    }
}

extension AppModel {
    /// The touch controls for `player`, on the app's clock.
    public func makeTouchControls(for player: PlayerViewModel) -> PlayerTouchControls {
        PlayerTouchControls(player: player, clock: clock, now: now)
    }

    /// The remote's controls for `player`, on the app's clock. `landing` is how long the floor bar
    /// stays after a seek lands, so the crossing it draws can play out.
    public func makeRemoteControls(for player: PlayerViewModel, landing: Duration) -> PlayerRemoteControls {
        PlayerRemoteControls(player: player, presenter: playback, clock: clock, landing: landing)
    }
}
