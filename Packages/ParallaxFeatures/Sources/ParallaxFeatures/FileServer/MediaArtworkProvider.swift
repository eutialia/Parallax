import CoreGraphics
import Foundation
import os
import OSLog
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback

/// A resolved tile artwork plus the source duration extracted while generating it. The duration
/// rides alongside the image so a file-server tile can show its runtime under the thumbnail; nil when the
/// source carries no artwork, or when no length was ever resolved for it — a sidecar image has no
/// video length of its own.
/// `nonisolated` for the same app-target MainActor-default reason as `FileThumbnailKey`: this value
/// is produced and compared inside the `MediaArtworkProvider` actor, and an inferred main-actor
/// isolation makes even `MediaArtwork.none` unreachable from there (an error under the Swift 6
/// language mode).
public nonisolated struct MediaArtwork: Sendable, Equatable {
    public let source: ArtworkSource
    public let duration: Duration?

    public static let none = MediaArtwork(source: .none, duration: nil)
}

/// Resolves a poster for a source-neutral `Item` that carries no server artwork — today only the
/// file-server path, which prefers a strict sidecar image beside the file, and otherwise asks the
/// thumbnailer for the file's own picture: its cover art, or a frame of its video.
///
/// Owns the whole generation pipeline so the call site (a grid tile's `.task`) stays trivial:
///   disk-cache hit (instant) → negative-cache skip (instant) → coalesced generation on a real miss.
///
/// **Coalescing scheduler.** Every key maps to at most one provider-owned generation `Task`
/// (`pending`). A second request for the same key — a re-appearing tile, or a prefetch that a tile
/// then visibly demands — joins that shared task rather than starting a duplicate. Each request
/// holds a CLAIM on it: a tile while it is on screen (`hold`), a folder level's prefetch while the
/// level is. The generation lives while any claim does and is cancelled
/// when the last one goes, so leaving a folder withdraws its work while scrolling within it does
/// not — the level still claims every key a tile of it asked for, and a scrolled-off tile only
/// withdraws its VISIBLE claim (`gate.demote`).
///
/// **Gate.** A multi-permit, two-band async gate (`ThumbnailGate`) bounds concurrent file-server work
/// with a per-host AIMD admission window. Visibly demanded keys outrank prefetch warming, and the
/// demand record is GATE-OWNED and COUNTED, bracketed here around each visible await
/// (`hold`): `promote` opens a claim before awaiting, `demote` closes it when the await
/// ends — by the tile's cancellation (scroll-off) or by the generation completing. So the band a
/// generation queues in always reflects what is on screen NOW — not what was when it was
/// scheduled. Without the demote half, a fast scroll left every transiently mounted tile queued at
/// visible priority in mount order, and the tiles actually on screen drained LAST (the
/// fetches-start-from-the-top bug). Each host seeds its window from link class (LAN → 3,
/// WAN/unknown → 1 — WAN seeds narrow because 2 concurrent WAN demuxes were MEASURED WORSE over
/// VPN on 2026-07-10: bandwidth contention, lockstep timeouts each wasting a full download) and
/// then grows on completion success / shrinks on transport fault. Two hosts never share one
/// budget; a struggling link self-throttles without a hardcoded permanent cap.
///
/// **Shared connections.** Generation opens shares through the app's `FileShares`, so an SMB read
/// borrows a warm connection from `SMBConnections`' pool and a WebDAV read rides its one
/// URLSession, instead of a fresh session per fetch. The sidecar read and the thumbnailer's reads
/// both go that way.
///
/// **Failure memory.** A generation failure is recorded both in-memory (fast path) and as a
/// persistent failure marker on disk, so a file that will not decode isn't re-attempted (and
/// re-charged the full timeout) every launch. Backoff is exponential, capped at 24h — never
/// permanent, so a decodable-but-slow-over-VPN file self-heals when circumstances change; Clear
/// Cache or a file change (new size/mtime = new key) resets early.
///
/// **Credentials** never leave this file in the clear: they're read from the Keychain via
/// `FileSourceResolver` and ride the share's reader, never logged.
public actor MediaArtworkProvider {

    /// Per-fetch outcome diagnostics. File NAMES only (never credentials, never full URLs);
    /// matches the `SMBRandomAccessReader` path-logging precedent.
    private static let log = Logger(subsystem: "com.lhdev.parallax", category: "thumbnails")

    private let cache: FileThumbnailCache
    private let thumbnailer: any Thumbnailing
    private let serverStore: ServerStore
    /// The app's shares. An SMB share's cold-connect latency also classes the link (LAN/WAN), which
    /// seeds each host's AIMD admission window (WAN/unknown start narrow; LAN starts wider); a
    /// WebDAV share has no class and starts narrow.
    private let connections: FileShares

    /// Multi-permit, two-band gate with per-host AIMD admission — see the type doc. WAN seeds at 1
    /// from the 2026-07-10 2-permit-worse-over-VPN measurement; the window then adapts per host.
    private let gate = ThumbnailGate()

    /// At most one generation per key, with the number of requests still holding it. The generation
    /// removes its own entry when it finishes; the last release removes it and cancels the task.
    private var pending: [FileThumbnailKey: (task: Task<MediaArtwork, Never>, claims: Int)] = [:]

    /// Hard ceiling on the thumbnailer. A fetch takes 1–3 s on LAN and measured 11.1 s over VPN, so
    /// 15 s keeps the slowest seen success and fails fast past it. Below the share's 20 s request
    /// deadline, so a silent share ends here too; reaching it never blames the file.
    private static let generationTimeout: TimeInterval = 15

    /// A resume frame is one keyframe the delivery usually holds already, read as the player
    /// closes, so it gets the sidecar's bound.
    private static let resumeFrameTimeout: TimeInterval = 10

    /// Sidecar reads are bounded tighter: a poster is small, and a sidecar that can't stream in ~10s
    /// is a wedge worth abandoning to the thumbnailer.
    private static let sidecarReadTimeout: TimeInterval = 10
    /// A sidecar image larger than this isn't a tile poster — skip it and ask the thumbnailer instead. 8 MiB
    /// comfortably covers a 4K-ish JPEG/PNG scraper poster without reading a misplaced huge file.
    private static let maxSidecarBytes: Int64 = 8 * 1024 * 1024
    /// Downscale sidecars to this long-edge before HEIC-encoding — a browse tile never needs more,
    /// and it caps the decode+store cost of an oversized poster.
    private static let sidecarMaxPixel = 1280

    /// In-memory MIRROR of the persistent failure state (attempts + when last recorded), the fast
    /// path consulted before the on-disk failure marker. Counts are adopted FROM the cache
    /// (`recordFailure`'s return value), never seeded independently — the disk marker is the source
    /// of truth, so a relaunch can't restart a permanently-poisoned key at attempt 1 and sneak past
    /// its backoff. Transient failures self-heal by backoff EXPIRY (exponential, capped), not by
    /// relaunch; expired entries are pruned on lookup so the map stays bounded over a long session.
    private var failures: [FileThumbnailKey: (attempts: Int, at: Duration)] = [:]
    /// The app's clock, read as time since this provider was built: the failure stamps, the
    /// generation budget and the logged timings.
    private let elapsed: @Sendable () -> Duration
    /// The sidecar read's ceiling sleeps on it.
    private let clock: any Clock<Duration>
    /// Wall time: the persisted failure marker is a date that has to survive a relaunch.
    private let now: @Sendable () -> Date
    private static let failureBackoff: Duration = .seconds(180)
    /// Backoff ceiling — deliberately NOT permanent: a decodable-but-slow file (one that times
    /// out over VPN but grabs in 1–3s on LAN) must get another chance when circumstances
    /// change. 24h means a chronically-failing key costs at most one 15s attempt per day, while a
    /// genuinely broken file stays effectively silenced.
    private static let maxBackoff: Duration = .seconds(24 * 3600)

    /// True while a player session owns the screen (driven by `AppModel` from
    /// `PlaybackPresenter.isPlayerPresent`). Generation HOLDS while set: the full-screen player
    /// covers the grid without cancelling its cells' `.task`s, so without this the pipeline keeps
    /// streaming file-server bytes over the same uplink the player is using (worst over VPN). Cache hits and
    /// negative-cache skips still return instantly — only demux waits (the permit is kept, so
    /// everything queued behind it is paused too).
    private var playbackActive = false
    private var playbackWaiters: [CheckedContinuation<Void, Never>] = []

    /// - Parameters:
    ///   - connections: the app's file servers, so browse + playback reuse the same warm
    ///     connections.
    ///   - cacheDirectory: where generated thumbnails are stored.
    public init(
        thumbnailer: any Thumbnailing,
        serverStore: ServerStore,
        connections: FileShares,
        cacheDirectory: URL,
        clock: any Clock<Duration>,
        now: @escaping @Sendable () -> Date
    ) {
        self.clock = clock
        self.now = now
        self.elapsed = clock.stopwatch()
        self.thumbnailer = thumbnailer
        self.serverStore = serverStore
        self.connections = connections
        self.cache = FileThumbnailCache(directory: cacheDirectory, now: now)
    }

    /// The artwork for a browsed file-server `Item`, coalescing onto (or starting) a shared generation on a
    /// miss. `sidecar` is the strict sibling-image match from the browse listing (nil = none), tried
    /// before the thumbnailer.
    ///
    /// Order matters for cost: the cache key is built from the ItemID's decoded path alone (no
    /// Keychain), so a disk hit or a negative-cache skip returns WITHOUT a Keychain round-trip or the
    /// gate. Only a genuine miss joins gated generation, claiming the key visibly for the lifetime
    /// of this await (`hold`).
    public func artwork(for item: Item, ref: FileServerRef, sidecar: FileEntry?) async -> MediaArtwork {
        guard let key = thumbnailKey(for: item, ref: ref) else { return .none }

        if let hit = await cache.existing(for: key) { return MediaArtwork(source: .local(hit.url), duration: hit.duration) }
        if await isNegativelyCached(key) { return .none }

        let generation = claim(key: key, item: item, ref: ref, sidecar: sidecar)
        return await hold(generation, key: key)
    }

    /// The picture of `item` where it was stopped `position` seconds in, when one was kept for
    /// that exact position and the film's thumbnail is a frame of it rather than a poster. A
    /// thumbnail stored before kinds were kept is made again, once, to learn which it is.
    func resumeFrame(of item: Item, ref: FileServerRef, sidecar: FileEntry?, at position: Double) async -> ArtworkSource? {
        guard let key = thumbnailKey(for: item, ref: ref),
              let url = await cache.resumeFrame(for: key, at: position),
              let thumbnail = await cache.existing(for: key)
        else { return nil }
        let kind = if let known = thumbnail.kind {
            known
        } else {
            await relearnedKind(of: key, item: item, ref: ref, sidecar: sidecar)
        }
        return kind == .frame ? .local(url) : nil
    }

    /// Makes `key`'s thumbnail again for what it shows, or nil when it could not be made.
    private func relearnedKind(
        of key: FileThumbnailKey, item: Item, ref: FileServerRef, sidecar: FileEntry?
    ) async -> ThumbnailKind? {
        guard !Task.isCancelled, await !isNegativelyCached(key) else { return nil }
        let generation = claim(key: key, item: item, ref: ref, sidecar: sidecar, replacingUnknownKind: true)
        _ = await hold(generation, key: key)
        return await cache.kind(key)
    }

    /// Keeps the picture `frame` decodes as `item`'s resume frame at `position` seconds. Kept for a
    /// poster too: a film played before its thumbnail was made cannot know it has one, so
    /// `resumeFrame` is where a poster wins. `frame` gives up at the deadline it is handed: the
    /// player is closing, and a share that stopped answering must not hold the tile's update or
    /// the delivery open.
    func keepResumeFrame(
        of item: Item, ref: FileServerRef, at position: Double,
        frame: @Sendable (Duration) async -> CGImage?
    ) async {
        guard let key = thumbnailKey(for: item, ref: ref) else { return }
        guard let image = await frame(.seconds(Self.resumeFrameTimeout)),
              let heic = try? await ImageTranscode.encodeHEIC(image)
        else { return }
        await cache.storeResumeFrame(heic, at: position, for: key)
    }

    /// Warms the viewport-ahead slices a browsed folder hands over as it scrolls — ~a dozen rows past
    /// the tile that just appeared, NOT the whole listing (explicit user policy, perception over
    /// completeness: scroll landings stay warm while a huge directory never fetches wall-to-wall).
    /// Claims the items not already cached or negatively cached — with no visible claim, so they
    /// queue in the prefetch band behind the tiles on screen. Runs on every link class.
    ///
    /// The caller is the folder level on screen, and cancelling it withdraws its work: every claim is
    /// released in one turn of this actor, so no queued generation takes the permit a withdrawn one
    /// frees. A claim on a generation that has finished is inert, so none is released before that.
    func prefetch(_ windows: AsyncStream<PrefetchWindow>, ref: FileServerRef) async {
        var claims: [(key: FileThumbnailKey, generation: Task<MediaArtwork, Never>)] = []
        for await window in windows {
            // Classify the host BEFORE scheduling: every generation bakes its link class at schedule
            // time, so without this an entire first-of-session batch reads nil — conservatively
            // WAN-serialised — and a LAN wall never sees its 3-permit concurrency until the batch
            // after. One probe checkout measures the class AND leaves a warm connection the first
            // fetch then reuses. Best-effort: a probe failure just leaves the batch conservative.
            await classifyHostIfNeeded(items: window.items, ref: ref)
            for item in window.items where !Task.isCancelled {
                guard let key = thumbnailKey(for: item, ref: ref) else { continue }
                if pending[key] == nil {
                    if await cache.existing(for: key) != nil { continue }
                    if await isNegativelyCached(key) { continue }
                }
                claims.append((key, claim(key: key, item: item, ref: ref, sidecar: window.sidecars[item.id])))
            }
        }
        for (key, generation) in claims { release(key, from: generation) }
    }

    /// Joins `key`'s pending generation, or starts one, and counts one more claim on it. Synchronous,
    /// so a generation never exists without a claim. Every claim is released once: a tile's by its
    /// `hold`, a level's by its `prefetch`.
    private func claim(
        key: FileThumbnailKey, item: Item, ref: FileServerRef, sidecar: FileEntry?, replacingUnknownKind: Bool = false
    ) -> Task<MediaArtwork, Never> {
        let generation = pending[key]?.task ?? Task { [self] in
            let artwork = await generate(
                key: key, item: item, ref: ref, sidecar: sidecar, replacingUnknownKind: replacingUnknownKind)
            // Only the release that removed this generation's entry cancels it, so an uncancelled
            // one still owns `pending[key]`; a cancelled one's slot may hold its replacement.
            if !Task.isCancelled { pending[key] = nil }
            return artwork
        }
        pending[key] = (generation, (pending[key]?.claims ?? 0) + 1)
        return generation
    }

    /// Awaits a tile's claimed generation and releases the claim when the await ends: on the caller's
    /// cancellation, or when the generation finishes. It also keeps a visible claim on
    /// `key` in the gate for the same span (`promote` opens it, `demote` closes it), so a tile that
    /// scrolls off moves its queued waiter behind the tiles still on screen.
    ///
    /// The two close paths RACE: a cancelled awaiter still returns when the generation finishes
    /// (awaiting a `Never`-failure `Task.value` doesn't propagate the awaiter's cancellation), so
    /// without the one-shot guard it would close twice — and the extra close would strip a claim a
    /// concurrent awaiter of the same key holds. Whichever path wins the lock closes; the loser is a
    /// no-op. The gate's visible claims are COUNTED, so a stale demote landing after a re-appearing
    /// tile's promote closes only its own claim.
    private func hold(_ generation: Task<MediaArtwork, Never>, key: FileThumbnailKey) async -> MediaArtwork {
        await gate.promote(key)
        let gate = gate
        let closed = OSAllocatedUnfairLock(initialState: false)
        @Sendable func close() async {
            let firstClose = closed.withLock { alreadyClosed in
                defer { alreadyClosed = true }
                return !alreadyClosed
            }
            guard firstClose else { return }
            await gate.demote(key)
            await self.release(key, from: generation)
        }
        let value = await withTaskCancellationHandler {
            await generation.value
        } onCancel: {
            Task { await close() }
        }
        await close()
        return value
    }

    /// Drops one claim on `generation`. The last one removes it from `pending` and cancels it: a
    /// queued one leaves the gate, an in-flight one stops at its next cancellation point. A
    /// generation that already finished has removed its own entry, so this is a no-op.
    private func release(_ key: FileThumbnailKey, from generation: Task<MediaArtwork, Never>) {
        guard let entry = pending[key], entry.task == generation else { return }
        guard entry.claims == 1 else {
            pending[key] = (generation, entry.claims - 1)
            return
        }
        pending[key] = nil
        generation.cancel()
    }

    /// Generations queued for a gate permit, per band. Test introspection only: a queued generation
    /// leaves no other trace until it is admitted.
    func queuedGenerations() async -> (visible: Int, prefetch: Int) {
        await gate.queueDepths()
    }

    /// The cache key for a browsed file-server item, or nil for a non-movie (anything else carries server
    /// artwork already) or an undecodable ItemID — the ONE home of the movie→key recipe shared by
    /// `artwork` and `prefetch`. The share + share-relative path decode from the ItemID with no
    /// Keychain read, so the key (and thus the cache + negative-cache lookups) is available before
    /// any I/O. The share is part of the key: one server-id spans every share on a host, so without
    /// it two shares' identical relative paths would share — and overwrite — one cached thumbnail.
    private func thumbnailKey(for item: Item, ref: FileServerRef) -> FileThumbnailKey? {
        guard case .movie(let movie) = item else { return nil }
        guard let (share, path) = FileSourceResolver.shareAndPath(for: item) else { return nil }
        return FileThumbnailKey(
            serverID: ref.id.rawValue, share: share, path: path,
            size: movie.size ?? 0, modifiedAt: movie.dateAdded
        )
    }

    /// One-time link classification for `ref`'s host, run before a prefetch batch schedules. Skips
    /// instantly once the pool knows the class; otherwise pays one Keychain read + one probe
    /// checkout (which the pool keeps warm for the first real fetch). Non-movie items can't build a
    /// context, so the probe rides the first movie in the batch.
    private func classifyHostIfNeeded(items: [Item], ref: FileServerRef) async {
        guard let first = items.first(where: { if case .movie = $0 { return true } else { return false } }),
              let ctx = try? await FileSourceResolver.context(for: first, ref: ref, serverStore: serverStore)
        else { return }
        _ = await ctx.share(ref, on: connections).measureLinkClass()
    }

    // MARK: - Generation

    /// One full generation: assemble the credentials (the only Keychain read), read the link
    /// class, acquire a gate permit for this host (or bail if
    /// the bounded prefetch backlog evicted this waiter or it was cancelled), run the held-permit pipeline
    /// (sidecar → thumbnailer), then release with a completion outcome that feeds the
    /// host's AIMD window. Never throws.
    private func generate(
        key: FileThumbnailKey, item: Item, ref: FileServerRef, sidecar: FileEntry?, replacingUnknownKind: Bool
    ) async -> MediaArtwork {
        // A bad ItemID or a lost password slot is not a decode failure and says nothing about the
        // link: nothing is poisoned and no permit is taken.
        guard let ctx = try? await FileSourceResolver.context(for: item, ref: ref, serverStore: serverStore) else {
            return .none
        }
        let share = ctx.share(ref, on: connections)
        // Link class seeds this host's admission window on first sight; subsequent admissions
        // adapt from completion outcomes (grow on success, shrink on transport fault).
        let host = ref.data.host
        let link = await share.linkClass

        guard await gate.wait(key: key, host: host, link: link) else {
            // Evicted from the bounded prefetch backlog (superseded by newer windows before any
            // permit) or cancelled: no file-server work happened, so record NOTHING — a visible request or
            // a re-entered window simply reschedules it once its claims are released.
            return .none
        }
        let (result, outcome) = await generateHoldingPermit(
            key: key, ctx: ctx, share: share, sidecar: sidecar, link: link, replacingUnknownKind: replacingUnknownKind)
        // No link class here: `link` was read before the (possibly minute-long) pipeline ran, and
        // the gate re-seeds only on a fresh arrival — see `ThumbnailGate.signal`.
        await gate.signal(host: host, outcome: outcome)
        return result
    }

    /// Runs under a held permit. Holds while a player owns the screen (the permit is kept), re-checks
    /// the disk + negative cache AFTER the hold (coalescing: a sibling's write or poisoning during a
    /// long session is seen on resume), then tries sidecar → thumbnailer.
    /// Returns the artwork plus the completion outcome for the LAST tier
    /// that actually ran (exactly one `signal` per `wait`). Never throws.
    ///
    /// Exits that never touched the network report `.inconclusive`: they release the permit without
    /// pretending the link proved anything.
    ///
    /// A cancelled generation stops at the next tier boundary, also `.inconclusive`. A tier swallows
    /// its own cancellation as a fall-through, and the probe and libsmb2 calls ignore cancellation,
    /// so without these checks a withdrawn generation would walk the rest of the ladder over the file server.
    private func generateHoldingPermit(
        key: FileThumbnailKey, ctx: FileSourceContext, share: any FileShare, sidecar: FileEntry?,
        link: LinkClass?, replacingUnknownKind: Bool
    ) async -> (MediaArtwork, ThumbnailFetchOutcome) {
        // Yield the uplink to playback first; the re-checks below run AFTER the hold.
        await awaitPlaybackIdle()
        guard !Task.isCancelled else { return (.none, .inconclusive) }

        if let hit = await cache.existing(for: key), !replacingUnknownKind || hit.kind != nil {
            return (MediaArtwork(source: .local(hit.url), duration: hit.duration), .inconclusive)
        }
        if await isNegativelyCached(key) { return (.none, .inconclusive) }

        let fileName = (ctx.path as NSString).lastPathComponent

        // Sidecar tier first: a strict sibling image is a truer poster than a mid-file frame, and
        // reading + downscaling a small image is far cheaper than a demux. ANY sidecar failure falls
        // through WITHOUT poisoning the key; the thumbnailer's outcome is what reaches `gate.signal`
        // (one signal per held permit), with the sidecar's transport fault folded in so a sidecar
        // that lost to the link can still shrink the AIMD window when the thumbnailer is quiet.
        var sidecarTransportFault = false
        if let sidecar {
            switch await trySidecar(sidecar: sidecar, ctx: ctx, share: share, key: key,
                                    fileName: fileName, link: link) {
            case .resolved(let art):
                return (art, .success)
            case .fellThrough(let transportFault):
                sidecarTransportFault = transportFault
            }
        }
        guard !Task.isCancelled else { return (.none, .inconclusive) }
        // The poster beside it may be what is cached: a frame must not replace it because the
        // link failed it this once.
        if replacingUnknownKind, sidecarTransportFault { return (.none, .transportFailure) }

        let grab = await thumbnail(
            ctx: ctx, share: share, key: key, fileName: fileName, link: link,
            sidecarTransportFault: sidecarTransportFault)
        guard sidecarTransportFault else { return (grab.artwork, grab.outcome) }
        // The sidecar's read is link evidence too. A thumbnail that came back overrides it: the
        // link demonstrably carried the file, so the earlier blip is stale news. Anything else and
        // the sidecar's fault is the best evidence this generation has. "Came back" is not
        // "stored": a failed disk write says nothing about the link that just carried the file.
        return (grab.artwork, grab.madeAThumbnail ? .success : .transportFailure)
    }

    /// A read or a thumbnail was still going at its ceiling.
    struct CeilingReached: Error {}

    /// `operation`, cancelled and failed with `CeilingReached` when it is still going after
    /// `seconds` on the app's clock. A cancelled caller cancels it and gets `CancellationError`.
    private func withCeiling<T: Sendable>(
        seconds: TimeInterval, operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let clock = clock
        return try await withThrowingTaskGroup(of: T.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await operation() }
            group.addTask {
                try await clock.sleep(for: .seconds(seconds))
                throw CeilingReached()
            }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    /// The sidecar tier: read the whole sibling image over a pooled reader (bounded by
    /// `sidecarReadTimeout`), downscale to tile resolution, HEIC-encode, and store with no duration of
    /// its own (a poster has none; any length already cached for the key survives).
    /// Returns the resolved artwork on success, or a fall-through to the thumbnailer. A fall-through
    /// is NEVER a poison — a missing/broken sidecar just means "ask the thumbnailer", not "this file is
    /// bad" — but it does carry whether the tier's own failure was LINK evidence, which the caller
    /// folds into the admission outcome.
    private func trySidecar(
        sidecar: FileEntry, ctx: FileSourceContext, share: any FileShare, key: FileThumbnailKey,
        fileName: String, link: LinkClass?
    ) async -> SidecarAttempt {
        let size = sidecar.size
        guard size > 0, size <= Self.maxSidecarBytes else { return .fellThrough(transportFault: false) }

        // The sidecar lives in the video's directory — build its share-relative path the same way the
        // browse view builds child paths (parent/name, or bare name at the directory root).
        let directory = (ctx.path as NSString).deletingLastPathComponent
        let sidecarPath = directory.isEmpty ? sidecar.name : "\(directory)/\(sidecar.name)"
        let reader = share.open(sidecarPath)
        let start = elapsed()
        do {
            let capped = Int(size)
            let data = try await withCeiling(seconds: Self.sidecarReadTimeout) {
                try await reader.read(offset: 0, length: capped)
            }
            guard let image = ImageTranscode.downscaledImage(from: data, maxPixelSize: Self.sidecarMaxPixel) else {
                throw SidecarFailure.undecodable
            }
            let heic = try await ImageTranscode.encodeHEIC(image)
            // Clean lifecycle → the pooled connection checks back in reusable.
            await reader.close()
            let elapsed = elapsed() - start
            guard let cached = await cache.store(heic, duration: nil, kind: .poster, for: key) else {
                // A write failure — not a decode failure, and the read itself worked. Fall through
                // without poisoning and without blaming the link.
                Self.log.info("thumbnail sidecar store failed: \(fileName, privacy: .public) [\(Self.context(link), privacy: .public)] — thumbnailer fallback")
                return .fellThrough(transportFault: false)
            }
            failures[key] = nil  // disk marker already cleared by store()
            Self.log.info("thumbnail generated: \(fileName, privacy: .public) [tier=sidecar \(Self.context(link), privacy: .public)] in \(elapsed.formattedSeconds, privacy: .public) (\(size.mibLabel, privacy: .public) read)")
            // A poster carries no video length, but the cache may already hold one for this exact
            // key (same size + mtime) from an earlier thumbnail — report what `store` actually
            // kept, so this tile doesn't lose a runtime label that a scroll-off/back would restore.
            return .resolved(MediaArtwork(source: .local(cached.url), duration: cached.duration))
        } catch {
            // The reader's own flag cannot see the tier's ceiling, which cancels the read from
            // outside, so the ceiling counts as link evidence in its own right.
            let transportFault = await reader.hadTransportFault || error is CeilingReached
            await reader.close()
            let elapsed = elapsed() - start
            Self.log.info("thumbnail sidecar FELL THROUGH: \(fileName, privacy: .public) [tier=sidecar \(Self.context(link), privacy: .public)] after \(elapsed.formattedSeconds, privacy: .public) (\(String(describing: error), privacy: .public)) — thumbnailer fallback")
            return .fellThrough(transportFault: transportFault)
        }
    }

    /// The thumbnailer's tier: it reads the file over one pooled reader, so credentials stay in
    /// the pool, and gives up at the generation's ceiling. A content-level failure poisons the
    /// key; a cancellation, a link fault, or a sidecar that lost to the link never does.
    private func thumbnail(
        ctx: FileSourceContext, share: any FileShare, key: FileThumbnailKey,
        fileName: String, link: LinkClass?, sidecarTransportFault: Bool
    ) async -> ThumbnailAttempt {
        let reader = share.open(ctx.path)
        let start = elapsed()
        do {
            let frame = try await withCeiling(seconds: Self.generationTimeout) { [thumbnailer] in
                try await thumbnailer.thumbnail(of: reader)
            }
            // Awaited: the caller releases the gate permit right after this returns, and the
            // pooled connection checks back in first.
            await reader.close()
            let elapsed = elapsed() - start
            failures[key] = nil
            Self.log.info("thumbnail generated: \(fileName, privacy: .public) [tier=thumbnailer \(Self.context(link), privacy: .public)] in \(elapsed.formattedSeconds, privacy: .public)")
            // A nil from store() is a WRITE failure, not a decode failure — return .none but do NOT
            // poison the key, so the next scroll retries instead of hiding a decodable file.
            guard let cached = await cache.store(frame.data, duration: frame.duration, kind: frame.isCover ? .poster : .frame, for: key) else {
                return ThumbnailAttempt(artwork: .none, outcome: .success, madeAThumbnail: true)
            }
            return ThumbnailAttempt(
                artwork: MediaArtwork(source: .local(cached.url), duration: cached.duration),
                outcome: .success,
                madeAThumbnail: true
            )
        } catch {
            let transportFault = await reader.hadTransportFault
            await reader.close()
            // The failure marker gates the sidecar too, so a sidecar that lost to the link must
            // get its retry: only a file whose every tier answered is remembered as failed.
            if Self.shouldRecordFailure(error: error, hadTransportFault: transportFault),
               !sidecarTransportFault, !Task.isCancelled {
                await recordFailure(key)
            }
            let elapsed = elapsed() - start
            Self.log.info("thumbnail FAILED: \(fileName, privacy: .public) [tier=thumbnailer \(Self.context(link), privacy: .public)] after \(elapsed.formattedSeconds, privacy: .public) (\(String(describing: error), privacy: .public))")
            // AIMD: shrink only when the LINK didn't keep up. The ceiling counts too: a generation
            // still going after the whole ceiling is the link not keeping up, fault recorded or
            // not. A cancelled generation is `.inconclusive` — nobody found out how the link was
            // doing.
            // A content-level miss is a real `.success`: the bytes arrived, the file just had no
            // picture to give.
            let outcome: ThumbnailFetchOutcome
            if error is CancellationError {
                outcome = .inconclusive
            } else if transportFault || error is CeilingReached {
                outcome = .transportFailure
            } else {
                outcome = .success
            }
            return ThumbnailAttempt(artwork: .none, outcome: outcome, madeAThumbnail: false)
        }
    }


    /// Whether a failed thumbnail should POISON the key (record a persistent failure marker).
    ///
    /// Only a content-level failure earns one. A transport-class fault means the FILE may be
    /// perfectly fine — the network blipped — a cancellation means nobody ever found out, and a
    /// grab still going at its ceiling can't tell a slow link from a slow file, so none of them may
    /// blacklist a file for hours. INDEPENDENT of the AIMD window outcome: poison and admission are
    /// separate axes (a content miss leaves the window alone but does poison; a blip is the
    /// reverse).
    ///
    /// `nonisolated static` and pure so the rule is testable without a share, a bridge, or a decode.
    nonisolated static func shouldRecordFailure(error: any Error, hadTransportFault: Bool) -> Bool {
        if error is CancellationError || error is CeilingReached { return false }
        if hadTransportFault { return false }
        return true
    }

    // MARK: - Cache management

    /// Total on-disk size of the generated thumbnail cache, for a Settings "Clear Cache" readout.
    public func cacheSize() async -> Int64 {
        await cache.totalSize()
    }

    /// Wipes the thumbnail cache and the in-memory failure backoff, so old entries regenerate and
    /// previously-undecodable files get a fresh attempt on next browse.
    public func clearCache() async {
        await cache.clear()
        failures.removeAll()
    }

    /// Forgets a removed server's thumbnails, on disk and in the failure backoff.
    public func forgetServer(_ id: ServerID) async {
        await cache.removeAll(server: id.rawValue)
        failures = failures.filter { $0.key.serverID != id.rawValue }
    }

    // MARK: - Playback hold

    /// Playback presentation gate, driven by `AppModel` from `PlaybackPresenter.isPlayerPresent`.
    /// Flipping to false releases every held generation; the released tiles then re-contend on the
    /// gate as usual. One serial caller awaits each edge, so they arrive in order.
    func setPlaybackActive(_ active: Bool) {
        guard active != playbackActive else { return }
        playbackActive = active
        guard !active else { return }
        let waiting = playbackWaiters
        playbackWaiters = []
        waiting.forEach { $0.resume() }
    }

    /// Whether generation is paused for a player on screen. Read by the artwork scenarios: a paused
    /// generation leaves no other trace.
    var isPausedForPlayback: Bool { playbackActive }

    /// Generations parked by the playback hold, holding their permits.
    var generationsPausedForPlayback: Int { playbackWaiters.count }

    /// Suspends while playback is active. Not cancellable: everything queued behind the held permit
    /// is paused anyway, so the resume only ever comes from `setPlaybackActive(false)`, and a
    /// generation cancelled meanwhile bails right after it (`generateHoldingPermit`).
    private func awaitPlaybackIdle() async {
        guard playbackActive else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // Re-check: playback may have ended between the guard above and this closure running
            // (actor turns can interleave across the awaits).
            guard playbackActive else { return continuation.resume() }
            playbackWaiters.append(continuation)
        }
    }

    // MARK: - Negative cache

    /// Whether `key` is still within its failure backoff. Consults the in-memory stamp first (fast
    /// path), then the persistent failure marker on the miss path (survives a relaunch). Backoff is
    /// `180s × 2^(attempts−1)` capped at 24h — never permanent (see `maxBackoff`); Clear Cache or a
    /// file change (new key) resets early.
    private func isNegativelyCached(_ key: FileThumbnailKey) async -> Bool {
        if let mem = failures[key] {
            if isBackedOff(attempts: mem.attempts, elapsed: elapsed() - mem.at) { return true }
            // Expired — prune the mirror entry so the map stays bounded over a long session. The
            // disk marker carries the SAME count with an older-or-equal stamp, so it reads expired
            // too; no need to consult it on this pass.
            failures.removeValue(forKey: key)
            return false
        }
        if let disk = await cache.failureState(for: key) {
            let elapsedSeconds = max(0, now().timeIntervalSince(disk.lastAttempt))
            return isBackedOff(attempts: disk.attempts, elapsed: .seconds(elapsedSeconds))
        }
        return false
    }

    private func isBackedOff(attempts: Int, elapsed: Duration) -> Bool {
        guard attempts > 0 else { return false }
        // Exponent clamped BEFORE shifting: a marker that has failed for months carries a large
        // attempt count, and an unclamped `1 << (attempts - 1)` would overflow. 2^9 × 180s already
        // exceeds the 24h ceiling, so the clamp changes nothing observable.
        let backoff = min(Self.failureBackoff * (1 << min(attempts - 1, 9)), Self.maxBackoff)
        return elapsed < backoff
    }

    private func recordFailure(_ key: FileThumbnailKey) async {
        // The disk marker owns the attempt count (it survives relaunch); mirror exactly what it
        // recorded so memory and disk can never disagree on how poisoned a key is.
        let recorded = await cache.recordFailure(for: key)
        failures[key] = (attempts: recorded.attempts, at: elapsed())
    }

    // MARK: - Diagnostics helpers

    /// `link=wan` — the shared diagnostic context fragment for the outcome logs. Permit counts are
    /// per-host adaptive state inside the gate, not a static fact of link class, so they are not
    /// fabricated here.
    private static func context(_ link: LinkClass?) -> String {
        "link=\(linkLabel(link))"
    }

    private static func linkLabel(_ link: LinkClass?) -> String {
        switch link {
        case .lan: "lan"
        case .wan: "wan"
        case nil: "unknown"
        }
    }

}

/// A sidecar tier failure that isn't a thrown file-server error (e.g. the bytes weren't a decodable image).
/// Routed through the same catch as a read throw so both fall through to the thumbnailer.
private enum SidecarFailure: Error {
    case undecodable
}

/// What the sidecar tier produced: a poster, or a fall-through to the thumbnailer that also reports
/// whether the tier's own failure was LINK evidence (a transport-class read fault or the tier's hard
/// timeout) rather than a missing/broken image.
///
/// `nonisolated` for the same app-target MainActor-default reason as `WaiterList` — it is produced
/// and consumed inside the `MediaArtworkProvider` actor.
nonisolated private enum SidecarAttempt {
    case resolved(MediaArtwork)
    case fellThrough(transportFault: Bool)
}

/// What the thumbnailer's tier produced: the artwork, the admission outcome, and — separately —
/// whether the thumbnailer gave a thumbnail.
///
/// "Made" and "stored" are different facts. A thumbnail whose disk write failed returns `.none`
/// artwork, and reading that as "no thumbnail" would make a failed write look like link trouble to
/// the sidecar-fault override above. The write is local; only the thumbnail says the link carried
/// the file.
///
/// `nonisolated` for the same app-target MainActor-default reason as `WaiterList`.
nonisolated private struct ThumbnailAttempt {
    let artwork: MediaArtwork
    let outcome: ThumbnailFetchOutcome
    let madeAThumbnail: Bool
}

nonisolated private extension Duration {
    /// "12.3s" — for the thumbnail outcome logs.
    var formattedSeconds: String {
        String(format: "%.1fs", fractionalSeconds)
    }
}

nonisolated private extension Int64 {
    /// "4.2 MiB" — fixed-format binary-MiB label shared by every outcome-log byte count
    /// (grep-able diagnostics, not UI — locale-aware `.byteCount` would vary separators/units).
    var mibLabel: String {
        String(format: "%.1f MiB", Double(self) / 1_048_576)
    }
}

// The gate and its waiter bookkeeping live in `ThumbnailGate.swift`.
