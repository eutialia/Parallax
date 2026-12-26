import Foundation
import os
import Nuke
import ParallaxCore

public actor ImagePipelineFactory {
    private let identityProvider: DeviceIdentityProvider
    /// The transport every pipeline's loader starts from.
    private let sessionConfiguration: URLSessionConfiguration
    /// Where each server's disk cache lives, one directory per server under it.
    private let cacheDirectory: URL
    /// Shared decoded-bitmap cache sized to the platform's Jetsam budget (e.g. 128 MB on tvOS,
    /// 256 MB on iOS) instead of Nuke's 512 MB default.
    private let imageCache: ImageCache
    private let linkQuality: ServerLinkQuality?
    // Resolved once and reused — the provider returns the SAME persisted
    // deviceID the auth layer uses, so image traffic and API traffic present
    // one consistent device identity instead of a per-launch random UUID.
    private var cachedIdentity: DeviceIdentity?
    // Store (token, pipeline) behind a lock so `cachedPipeline(for:)` can hand already-built
    // pipelines to `LazyImageRenderer` synchronously on Frame 0 without an actor hop or a
    // second `body` pass, while writes stay serialized on this actor.
    private let pipelinesByServer = OSAllocatedUnfairLock<[ServerID: (token: String, pipeline: ImagePipeline)]>(
        initialState: [:]
    )

    public init(
        identityProvider: DeviceIdentityProvider,
        sessionConfiguration: URLSessionConfiguration = .default,
        cacheDirectory: URL,
        memoryCacheCostLimit: Int = ImageCache.defaultCostLimit(),
        linkQuality: ServerLinkQuality? = nil
    ) {
        self.identityProvider = identityProvider
        self.sessionConfiguration = sessionConfiguration
        self.cacheDirectory = cacheDirectory
        self.imageCache = ImageCache(costLimit: memoryCacheCostLimit)
        self.linkQuality = linkQuality
    }

    /// Synchronous fast-path lookup for a pipeline already built for `session`'s current token.
    /// Returns `nil` before the first `pipeline(for:)` call or after token rotation, letting
    /// callers fall back to the async `pipeline(for:)` path once while avoiding per-tile actor
    /// hops and placeholder frames on every subsequent render.
    nonisolated public func cachedPipeline(for session: Session) -> ImagePipeline? {
        pipelinesByServer.withLock { map in
            guard let entry = map[session.id], entry.token == session.accessToken else { return nil }
            return entry.pipeline
        }
    }

    public func pipeline(for session: Session) async -> ImagePipeline {
        if let cached = cachedPipeline(for: session) {
            return cached
        }
        // Either no cached pipeline OR token has rotated (sign-out + sign-in
        // to same server). Drop our reference to any stale pipeline so it (and
        // its old-token URLSession) can be torn down once the view layer
        // switches over and cancels the in-flight tasks bound to it.
        pipelinesByServer.withLock { $0[session.id] = nil }
        let identity = await resolveIdentity()
        let pipeline = Self.makePipeline(
            session: session,
            identity: identity,
            base: sessionConfiguration,
            cacheDirectory: cacheDirectory,
            imageCache: imageCache,
            linkQuality: linkQuality
        )
        pipelinesByServer.withLock { $0[session.id] = (session.accessToken, pipeline) }
        return pipeline
    }

    /// Raw bytes for one image reference, through the session's own pipeline.
    ///
    /// For the callers that want the ENCODED image rather than a decoded, displayable one — the
    /// player's accent extraction, which needs a `Data` it can hand to ImageIO off the main
    /// thread. Routing it here rather than through a bare `URLSession` is what carries the auth
    /// header (image endpoints reject anonymous reads on an auth-required server) and keeps
    /// Nuke's types inside this package.
    ///
    /// It shares the pipeline, the auth header, and the cache STORE with every poster tile — not
    /// their cache entries: Nuke keys on the request URL and `maxWidth` is part of it, so a
    /// thumbnail-sized request is its own key and never hits (or pollutes) a tile's.
    ///
    /// Nil on any failure — no ref that resolves to a URL, a transport error, a 4xx. Every caller
    /// so far treats artwork as decoration, so there is nothing to report.
    public func imageData(for ref: ImageRef, session: Session, maxWidth: Int? = nil) async -> Data? {
        guard let url = ImageURLBuilder.url(serverURL: session.serverURL, ref: ref, maxWidth: maxWidth)
        else { return nil }
        return try? await pipeline(for: session).data(for: ImageRequest(url: url)).0
    }

    /// Raw JPEG bytes for one trickplay sprite-sheet tile, through the session's own pipeline so
    /// it shares auth headers and in-flight request coalescing without evicting posters/backdrops
    /// from the shared image disk or memory cache (the scrub preview loader owns a bounded
    /// session LRU). Nil when the server has no such tile; throws when the request never got an answer.
    public func trickplayTileData(
        itemID: ItemID,
        mediaSourceID: String,
        width: Int,
        index: Int,
        session: Session
    ) async throws -> Data? {
        guard let url = ImageURLBuilder.trickplayTileURL(
            serverURL: session.serverURL,
            itemID: itemID,
            mediaSourceID: mediaSourceID,
            width: width,
            index: index
        ) else { return nil }
        let request = ImageRequest(url: url, options: [.disableMemoryCache, .disableDiskCache])
        do {
            return try await pipeline(for: session).data(for: request).0
        } catch ImagePipeline.Error.dataLoadingFailed(let error) where error is DataLoader.Error {
            return nil
        }
    }

    private func resolveIdentity() async -> DeviceIdentity {
        if let cachedIdentity { return cachedIdentity }
        let identity = await identityProvider.current()
        cachedIdentity = identity
        return identity
    }

    nonisolated private static func authorizationHeader(identity: DeviceIdentity, token: String) -> String {
        // Jellyfin's MediaBrowser auth header — token is included on every
        // request, not just login. Image endpoints reject anonymous reads
        // when the server is configured to require auth.
        "MediaBrowser " + [
            "Client=\"\(identity.client)\"",
            "Device=\"\(identity.deviceName)\"",
            "DeviceId=\"\(identity.deviceID)\"",
            "Version=\"\(identity.version)\"",
            "Token=\"\(token)\"",
        ].joined(separator: ", ")
    }

    nonisolated private static func makePipeline(
        session: Session,
        identity: DeviceIdentity,
        base: URLSessionConfiguration,
        cacheDirectory: URL,
        imageCache: ImageCache,
        linkQuality: ServerLinkQuality?
    ) -> ImagePipeline {
        // A copy: the configuration is a shared reference, and the token header is this pipeline's.
        let urlSessionConfig = base.copy() as! URLSessionConfiguration
        urlSessionConfig.httpAdditionalHeaders = [
            "Authorization": authorizationHeader(identity: identity, token: session.accessToken),
        ]
        // Nuke's `DataCache` is the sole disk cache; leaving `URLCache` enabled double-caches
        // every poster/backdrop into SQLite and adds lookup overhead on every request.
        urlSessionConfig.urlCache = nil
        urlSessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        urlSessionConfig.timeoutIntervalForRequest = 30

        let dataLoader = DataLoader(configuration: urlSessionConfig)
        if let linkQuality {
            dataLoader.delegate = LinkMetricsDelegate(serverID: session.id.rawValue, linkQuality: linkQuality)
        }

        var pipelineConfig = ImagePipeline.Configuration()
        pipelineConfig.dataLoader = dataLoader
        pipelineConfig.imageCache = imageCache
        pipelineConfig.dataCache = try? DataCache(path: cacheDirectory.appending(
            path: "com.lhdev.parallax.images.\(session.id.rawValue)", directoryHint: .isDirectory
        ))
        // Store processed variants (e.g. trimmed logos) on disk so processing doesn't re-run
        // across launches, and use hardware-accelerated `preparingForDisplay()` for poster and
        // backdrop decompression instead of CPU CGContext redraw.
        pipelineConfig.dataCachePolicy = .automatic
        pipelineConfig.isUsingPrepareForDisplay = true
        return ImagePipeline(configuration: pipelineConfig)
    }
}

/// Forwards Nuke `URLSessionTaskMetrics` into `ServerLinkQuality` so poster and backdrop fetches
/// seed real wire throughput and RTT before the user taps Play.
private final class LinkMetricsDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let serverID: String
    let linkQuality: ServerLinkQuality

    init(serverID: String, linkQuality: ServerLinkQuality) {
        self.serverID = serverID
        self.linkQuality = linkQuality
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        if let sample = LinkSample.from(metrics: metrics) {
            linkQuality.record(sample, for: serverID)
        }
    }
}
