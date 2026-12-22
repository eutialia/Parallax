import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

/// The app-scoped service graph, one instance of each, shared by every screen.
public struct AppServices {
    public let settings: SettingsStore
    public let serverStore: ServerStore
    /// Last-known Home feed + library lists on disk, so a launch opens on real content and
    /// revalidates behind it instead of staring at a skeleton. Shared by every cached surface —
    /// one generic store, one directory, one schema version.
    public let snapshots: SnapshotStore
    public let sessionManager: SessionManager
    /// The sign-in transport `sessionManager` runs on, for screens that talk to a server outside a
    /// session (the server-detail reachability probe).
    public let clientFactory: any JellyfinClientFactory
    public let deviceIdentityProvider: DeviceIdentityProvider
    public let lanDiscovery: LANServerDiscovery
    public let jellyfinLibraryRepoFactory: @Sendable (Session) async -> LibraryRepository
    /// The app's file servers: ONE SMB connection pool and one WebDAV session, shared by browsing,
    /// the thumbnail provider and the playback resolver, so a browse-then-play flow reuses the
    /// same signed-in connections (and the one LAN/WAN classification) instead of signing in per
    /// surface.
    public let fileShares: FileShares
    /// One share of a saved server, signed in with the password from the Keychain (slot
    /// `token-<id>`). The one place a saved server's shares are opened, so every surface shares
    /// the same credential read and the same pooled connections.
    public let openShare: @Sendable (FileServerRef, _ share: String) async throws -> any FileShare
    /// What a saved server offers to pick, signed in with the password from the Keychain.
    public let listShares: @Sendable (FileServerRef) async throws -> [OfferedShare]
    /// Foreground-reactivation hook: flushes dead idle SMB connections after the OS kills every
    /// socket during sleep, so the next browse re-list cold-connects instead of borrowing a corpse.
    public let flushSMBConnections: @Sendable () async -> Void
    public let imagePipelineFactory: ImagePipelineFactory
    public let deviceProfileBuilder: DeviceProfileBuilder
    public let playbackInfoFactory: @Sendable (Session) async -> PlaybackInfoService
    public let playbackEngineFactory: @MainActor @Sendable () -> any PlaybackEngine
    public let audioSession: any AudioSessionControlling
    let makeNowPlaying: @MainActor @Sendable () -> any NowPlayingUpdating
    /// Sidecar subtitle bytes travel over the same transport as every Jellyfin request.
    let urlSession: URLSession
    /// Pre-warms resumed Jellyfin HLS transcodes so only one server ffmpeg job starts.
    let hlsResumeWarmer: HLSResumeWarmer
    /// Shared HTTP `User-Agent` sent by both `HLSResumeWarmer` and `AVURLAsset` for Jellyfin
    /// streams so Jellyfin's User-Agent-keyed transcode hash matches across both.
    let hlsUserAgent: String
    public let smbDiscovery: SMBBonjourDiscovery
    /// Local resume positions for file-server playback: no server holds them.
    public let fileResumeStore: FileResumeStore
    /// Resolves a browsed file-server `Item` into a ready-to-play `FilePlaybackItem` (decodes the share
    /// path, reads the Keychain password, matches sidecar subs). Shares the graph's `ServerStore` so a tapped file resolves its
    /// credentials from the same slot it was browsed under, and the graph's pool so its sidecar
    /// lister and probe/subtitle readers ride the warm connections.
    public let filePlaybackResolver: FilePlaybackResolver
    /// Generates + caches frame-grab posters for source-neutral items that carry no server
    /// artwork (file servers). App-scoped so generated thumbnail URLs survive grid teardown/re-entry.
    public let mediaArtworkProvider: MediaArtworkProvider
    /// Live per-server transport quality (RTT & throughput) observed from real API, image, and
    /// file-probe traffic; reset on network path transitions by `ConnectivityMonitor`.
    public let linkQuality: ServerLinkQuality
    public let diagnosticsLog: DiagnosticsLog
    let makeDiagnosticsHandoff: @Sendable (DiagnosticsExportFile) -> any DiagnosticsHandoffServing

    /// - Parameter onTokenRejected: every library and playback client reports here when a server
    ///   rejects our access token. The sign-in client is deliberately NOT wired: a 401 while
    ///   signing in is a wrong password, not a dead session.
    init(environment: AppEnvironment, onTokenRejected: @escaping @Sendable (Session) -> Void) {
        // UserDefaults is documented thread-safe; the SDK just doesn't mark it Sendable.
        nonisolated(unsafe) let defaults = environment.defaults
        let settings = SettingsStore(defaults: defaults)
        self.settings = settings
        // The store is handed to `ServerStore` too: removing or invalidating a server is where its
        // cached payloads must be dropped, and that's the one actor both paths go through.
        snapshots = SnapshotStore(container: environment.storageDirectory.appending(
            path: "Snapshots", directoryHint: .isDirectory
        ))
        let store = ServerStore(settings: settings, keychain: environment.keychain, snapshots: snapshots)
        serverStore = store
        let identity = DeviceIdentityProvider(
            client: environment.clientName,
            deviceName: environment.deviceName,
            version: environment.appVersion,
            settings: settings
        )
        deviceIdentityProvider = identity
        let clientFactory = DefaultJellyfinClientFactory(
            identityProvider: identity,
            sessionConfiguration: environment.urlSessionConfiguration,
            clock: environment.clock
        )
        self.clientFactory = clientFactory
        sessionManager = SessionManager(serverStore: store, factory: clientFactory)
        lanDiscovery = LANServerDiscovery(clock: environment.clock, broadcaster: environment.lanBroadcaster)

        let linkQuality = ServerLinkQuality()
        self.linkQuality = linkQuality

        // One repo per server, reused across every screen (see LibraryRepositoryStore). Both
        // factories delegate to the same store so there is never more than one LibraryRepository
        // per server alive at once.
        let repoStore = LibraryRepositoryStore(clientFactory: DefaultJellyfinLibraryClientFactory(
            identityProvider: identity,
            onTokenRejected: onTokenRejected,
            sessionConfiguration: environment.urlSessionConfiguration,
            linkQuality: linkQuality
        ))
        jellyfinLibraryRepoFactory = { session in await repoStore.repository(for: session) }

        // One PlaybackInfoService per server, token-keyed — mirrors the LibraryRepositoryStore
        // wiring above.
        let playbackStore = PlaybackInfoServiceStore(
            clientFactory: DefaultJellyfinPlaybackClientFactory(
                identityProvider: identity,
                onTokenRejected: onTokenRejected,
                sessionConfiguration: environment.urlSessionConfiguration,
                linkQuality: linkQuality
            ),
            clock: environment.clock
        )
        playbackInfoFactory = { session in await playbackStore.service(for: session) }

        let shares = FileShares(
            smb: environment.smbConnections,
            webDAV: WebDAVConnections(configuration: environment.urlSessionConfiguration))
        fileShares = shares
        let lifecycle = environment.diagnosticsLog.channel(category: "AppLifecycle")
        flushSMBConnections = {
            lifecycle.mark("→ foreground SMB flush")
            await shares.smb.flushIdle()
            lifecycle.mark("← foreground SMB flush")
        }
        // The password comes through `ServerStore.fileServerPassword(for:)`, which throws
        // `.auth(.credentialUnavailable)` on a lost Keychain slot instead of degrading to an
        // empty-password logon the server rejects with an error that reads as its fault (the
        // live-NAS EPERM incident).
        openShare = { ref, share in
            let password = try await store.fileServerPassword(for: ref.id)
            return shares.share(ref.data, share, password: password)
        }
        listShares = { ref in
            let password = try await store.fileServerPassword(for: ref.id)
            return try await shares.offered(ref.data, password: password)
        }

        // Image traffic presents the persisted deviceID from the same provider as auth, rather
        // than a per-launch random UUID.
        imagePipelineFactory = ImagePipelineFactory(
            identityProvider: identity,
            sessionConfiguration: environment.urlSessionConfiguration,
            cacheDirectory: environment.cachesDirectory,
            memoryCacheCostLimit: environment.imageMemoryCacheCostLimit,
            linkQuality: linkQuality
        )
        let profileBuilder = DeviceProfileBuilder(probe: environment.capabilityProbe)
        deviceProfileBuilder = profileBuilder
        playbackEngineFactory = environment.makePlaybackEngine
        audioSession = environment.audioSession
        makeNowPlaying = environment.makeNowPlaying
        let session = URLSession(configuration: environment.urlSessionConfiguration)
        urlSession = session
        let userAgent = "\(environment.clientName)/\(environment.appVersion)"
        hlsUserAgent = userAgent
        hlsResumeWarmer = HLSResumeWarmer(session: session, userAgent: userAgent, clock: environment.clock)
        diagnosticsLog = environment.diagnosticsLog
        makeDiagnosticsHandoff = environment.makeDiagnosticsHandoff

        smbDiscovery = SMBBonjourDiscovery(browse: environment.browseSMBServices)
        let resumeStore = FileResumeStore(defaults: defaults, now: environment.now)
        fileResumeStore = resumeStore
        let artworkProvider = MediaArtworkProvider(
            thumbnailer: environment.thumbnailer,
            serverStore: store,
            connections: shares,
            cacheDirectory: environment.cachesDirectory.appending(path: "SMBThumbnails", directoryHint: .isDirectory),
            clock: environment.clock,
            now: environment.now
        )
        mediaArtworkProvider = artworkProvider
        filePlaybackResolver = FilePlaybackResolver(
            serverStore: store, connections: shares, resumeStore: resumeStore, artworkProvider: artworkProvider,
            clock: environment.clock, deviceProfileBuilder: profileBuilder, linkQuality: linkQuality
        )
    }
}
