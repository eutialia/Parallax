import Foundation
import ParallaxCore

/// Identity of a file-server file for thumbnail caching.
///
/// Keyed on the owning server's id, the share, and the share-relative path, then the file's size
/// and modification date. A single server
/// hosts many shares, so the SHARE is what keeps two files at the same share-relative path on
/// different shares of one host (both `Movies/Film.mkv`) from colliding; size+mtime mean a changed
/// file produces a different key — the stale thumbnail is bypassed rather than served.
/// Pure value identity — must stay usable as a dictionary key from plain (non-MainActor) actors
/// (`MediaArtworkProvider`, `ThumbnailGate`). With the app target's default MainActor isolation,
/// an unmarked type's synthesized `Hashable` would be MainActor-isolated and illegal to call from
/// those actors' dictionary operations.
nonisolated struct FileThumbnailKey: Hashable, Sendable {
    let serverID: String  // the server's ServerID.rawValue: "smb-<host>" or "webdav-<address>"
    let share: String     // the share the file lives on; one host serves many, so this discriminates them
    let path: String      // share-relative path, e.g. "Movies/Film.mkv"
    let size: Int64
    let modifiedAt: Date?
}

/// A cached thumbnail: its on-disk image plus the source duration persisted alongside it (a small
/// `.dur` sidecar). `duration` is nil when none was stored — a sidecar-image thumbnail (which has no
/// video length), an old entry written before duration extraction, or a file the thumbnailer couldn't
/// read a length from.
nonisolated struct CachedThumbnail: Sendable, Equatable {
    let url: URL
    let duration: Duration?
    /// What the image shows, or nil for one stored before kinds were kept or whose marker failed
    /// to write.
    let kind: ThumbnailKind?
}

/// What a cached thumbnail shows: a frame of the video, or a poster (the file's cover art or an
/// image beside it).
nonisolated enum ThumbnailKind: String, Sendable, CaseIterable {
    case frame, poster
}

/// Disk-backed store of locally generated file-server thumbnails — a PURE storage layer (no generation,
/// no concurrency policy; `MediaArtworkProvider` owns those).
///
/// New writes are HEIC (`.heic`) — a video frame / sidecar poster is a photographic still, which the
/// lossy codec stores a fraction of the size PNG's lossless coder would. `existing(for:)` still
/// reads a legacy `.png` from before the codec switch: regenerating a whole wall at ~11s/tile over
/// VPN just because the extension changed would be hostile, so PNGs are read as-is and retired by
/// LRU eviction. A DELIBERATE exception to delete-over-deprecate — the cost of deletion falls on the
/// user's bandwidth, not the codebase.
///
/// Four data kinds ride each key's base name:
///  - `.heic`/`.png` — the image itself (the eviction unit).
///  - `.dur` — the source duration in milliseconds (best-effort; absence just yields nil duration).
///  - `.frame` or `.poster` — an empty marker saying what the image shows. Neither, for an image
///    stored before kinds were kept.
///  - `.failures` — a PERSISTENT failure marker (attempt count + last-attempt epoch) so a file the
///    thumbnailer can't decode isn't re-attempted (and re-charged the full timeout) on every launch. The
///    size+mtime in the base name means a changed file self-invalidates its marker along with its
///    stale image. `MediaArtworkProvider` reads it to compute an exponential backoff.
///
/// Splitting `existing` (peek) from `store` (write) lets the caller distinguish a generation failure
/// (never calls `store`) from a write failure (`store` returns nil) — they must not be conflated, or
/// a write blip would poison a perfectly decodable file. The produced URL feeds `ArtworkSource.local(_:)`.
actor FileThumbnailCache {
    private let directory: URL
    private let fileManager = FileManager.default
    private let now: @Sendable () -> Date

    /// Total cache-size ceiling. At ~30–120 KB per HEIC this holds several thousand thumbnails —
    /// generous for a NAS library. Once exceeded, `sweep()` evicts least-recently-accessed first.
    static let sizeCapBytes: Int64 = 150 * 1024 * 1024
    /// Post-sweep target — trimming to below the cap (not exactly to it) keeps a sweep from
    /// re-firing on the very next write.
    static let trimTargetBytes: Int64 = 120 * 1024 * 1024
    /// Sweep cadence: the directory scan is amortised over this many writes rather than run on
    /// every miss. The sha256-size-mtime filename self-invalidates (a changed file is a new
    /// file), so between sweeps the only unbounded growth is orphaned old-version entries.
    private static let sweepInterval = 32
    private var writesSinceSweep: Int

    /// The image extensions the cache reads, newest-codec first. `existing` probes them in order, so
    /// a key that has both (a legacy PNG never overwritten by a later HEIC store) resolves to the
    /// HEIC and the PNG ages out via LRU.
    /// Internal rather than private so the tests assert against the extensions the cache actually
    /// writes and probes, instead of re-typing "heic"/"png".
    static let imageExtensions = ["heic", "png"]

    /// The extension every new write uses — `imageExtensions` is newest-codec first.
    static var currentImageExtension: String { imageExtensions[0] }
    /// The pre-HEIC extension `existing` still honours so an old cache isn't invalidated wholesale.
    static var legacyImageExtension: String { imageExtensions[1] }

    /// - Parameters:
    ///   - directory: where thumbnails live (`<Caches>/SMBThumbnails/` in the app).
    ///   - now: wall time for the failure marker's stamp and its expiry (`AppEnvironment.now`).
    init(directory: URL, now: @escaping @Sendable () -> Date) {
        self.now = now
        // Start "due": the first store of a session sweeps once, bounding a cache that persisted
        // across launches (the counter resets per process; the on-disk directory does not, so a
        // purely write-amortised cadence could blow past the cap after relaunch before catching up).
        self.writesSinceSweep = Self.sweepInterval
        self.directory = directory
    }

    /// The cached thumbnail for `key` if a file already exists, else nil. Never generates. The
    /// returned record carries the duration read from the base name's `.dur` sidecar (nil if absent).
    ///
    /// On a hit it stamps the file's access date to now so `sweep()` can evict by TRUE recency: iOS
    /// does not bump a file's access time on a plain `stat`/read, so the cache must set it explicitly
    /// (the same technique Nuke's `DataCache` uses) — otherwise eviction silently degrades to
    /// oldest-written-first regardless of how often a thumbnail is actually viewed.
    func existing(for key: FileThumbnailKey) -> CachedThumbnail? {
        let base = Self.baseName(for: key)
        adoptUnprefixedFiles(of: key, as: base)
        for ext in Self.imageExtensions {
            let url = directory.appendingPathComponent("\(base).\(ext)")
            guard fileManager.fileExists(atPath: url.path) else { continue }
            touchAccessDate(url)
            return CachedThumbnail(url: url, duration: readDuration(base: base), kind: kind(base: base))
        }
        return nil
    }

    /// What `key`'s thumbnail shows, when that is known.
    func kind(_ key: FileThumbnailKey) -> ThumbnailKind? {
        kind(base: Self.baseName(for: key))
    }

    // MARK: - Resume frames

    /// The picture of `key`'s film where it was stopped `position` seconds in, if one was kept
    /// for that exact position. Each position names its own file, so a newer stop is a new image
    /// to whatever shows it rather than a changed one behind the same URL.
    func resumeFrame(for key: FileThumbnailKey, at position: Double) -> URL? {
        let url = resumeFrameURL(base: Self.baseName(for: key), at: position)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        touchAccessDate(url)
        return url
    }

    /// Keeps `data` as the picture of `key`'s film at `position`, in place of any it held for
    /// another position. A film has one stopping point, so one resume frame.
    func storeResumeFrame(_ data: Data, at position: Double, for key: FileThumbnailKey) {
        let base = Self.baseName(for: key)
        let prefix = Self.resumeFramePrefix(base: base)
        let url = resumeFrameURL(base: base, at: position)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            return
        }
        let stale = (try? fileManager.contentsOfDirectory(atPath: directory.path))?
            .filter { $0.hasPrefix(prefix) && $0 != url.lastPathComponent } ?? []
        stale.forEach { try? fileManager.removeItem(at: directory.appendingPathComponent($0)) }
        writesSinceSweep += 1
        if writesSinceSweep >= Self.sweepInterval {
            writesSinceSweep = 0
            sweep()
        }
    }

    private static func resumeFramePrefix(base: String) -> String { "\(base)-resume-" }

    /// `<base>-resume-<milliseconds>.heic`.
    private func resumeFrameURL(base: String, at position: Double) -> URL {
        let milliseconds = Int64((position * 1000).rounded())
        return directory.appendingPathComponent(
            "\(Self.resumeFramePrefix(base: base))\(milliseconds).\(Self.currentImageExtension)")
    }

    /// Renames a thumbnail written before names carried their server, with its duration, to the
    /// name `removeAll(server:)` finds, so it is shown without being made again over the network.
    private func adoptUnprefixedFiles(of key: FileThumbnailKey, as base: String) {
        let old = Self.unprefixedBaseName(for: key)
        for ext in Self.imageExtensions + ["dur"] {
            let from = directory.appendingPathComponent("\(old).\(ext)")
            guard fileManager.fileExists(atPath: from.path) else { continue }
            try? fileManager.moveItem(at: from, to: directory.appendingPathComponent("\(base).\(ext)"))
        }
    }

    /// Deletes every thumbnail, duration and failure marker stored for `serverID`.
    func removeAll(server serverID: String) {
        let prefix = Self.serverPrefix(serverID)
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
            try? fileManager.removeItem(at: entry)
        }
    }

    /// Writes `data` as the `.heic` thumbnail for `key` (plus `duration` as a `.dur` sidecar when
    /// present; a nil `duration` leaves any existing sidecar alone — see below),
    /// returning the cached record, or nil if the image write fails (createDirectory /
    /// atomic-write error). A nil here means a STORAGE failure, NOT a generation failure — the caller
    /// already produced valid bytes — so the caller must not treat it as a reason to negative-cache
    /// the key. No partial file is left behind on failure. A failure marker for the key goes, as
    /// does a legacy PNG of it.
    func store(_ data: Data, duration: Duration?, kind: ThumbnailKind, for key: FileThumbnailKey) -> CachedThumbnail? {
        let base = Self.baseName(for: key)
        let url = directory.appendingPathComponent("\(base).\(Self.currentImageExtension)")
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        // A legacy PNG left beside it would age out first and take this image's sidecars with it.
        Self.imageExtensions.filter { $0 != Self.currentImageExtension }.forEach {
            try? fileManager.removeItem(at: directory.appendingPathComponent("\(base).\($0)"))
        }
        removeFailure(base: base)
        removeKind(base: base)
        let storedKind = fileManager.createFile(atPath: kindURL(base: base, kind).path, contents: nil) ? kind : nil
        // Persist the duration sidecar and report back ONLY what actually reached disk: a failed
        // sidecar write means a later `existing(for:)` reads nil, so store() must return nil too —
        // otherwise the same key shows a duration now and none after a scroll-off/scroll-back.
        //
        // A nil duration PRESERVES whatever sidecar is already there. The key embeds size + mtime,
        // so an existing sidecar was written for this exact file and is still true; the caller
        // simply couldn't read a length this time (a playback backfill capture without one).
        // Deleting it stripped the runtime label off a tile a full generation had
        // already measured.
        let persistedDuration: Duration?
        if let duration {
            if writeDuration(duration, base: base) {
                persistedDuration = duration
            } else {
                removeDuration(base: base)
                persistedDuration = nil
            }
        } else {
            persistedDuration = readDuration(base: base)
        }

        // Amortise the bounded-LRU sweep across writes — never on the read/hit path, so the steady
        // state (all thumbnails cached) costs nothing.
        writesSinceSweep += 1
        if writesSinceSweep >= Self.sweepInterval {
            writesSinceSweep = 0
            sweep()
        }
        return CachedThumbnail(url: url, duration: persistedDuration, kind: storedKind)
    }

    // MARK: - Failure markers

    /// The persistent failure state for `key`, or nil when no `.failures` marker exists (never failed,
    /// or a prior success cleared it, or the file changed so the new key reads a fresh base). The
    /// provider turns `attempts` into an exponential backoff (capped, never permanent).
    func failureState(for key: FileThumbnailKey) -> (attempts: Int, lastAttempt: Date)? {
        failureState(at: failURL(base: Self.baseName(for: key)))
    }

    private func failureState(at url: URL) -> (attempts: Int, lastAttempt: Date)? {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        // "attempts lastEpoch" — whitespace/newline separated (written as two lines).
        let fields = text.split(whereSeparator: { $0 == "\n" || $0 == " " })
        guard fields.count >= 2,
              let attempts = Int(fields[0]), attempts > 0,
              let epoch = TimeInterval(fields[1])
        else { return nil }
        return (attempts, Date(timeIntervalSince1970: epoch))
    }

    /// The last-attempt stamp inside a `.failures` marker, or nil if unreadable (an unreadable marker
    /// reads as fresh — never expire what can't be parsed, the write path will overwrite it).
    private func failMarkerStamp(at url: URL) -> Date? {
        failureState(at: url)?.lastAttempt
    }

    /// Records one more generation failure for `key`: increments the attempt count and stamps the
    /// current epoch. Returns the state just recorded so the caller's in-memory mirror adopts the
    /// SAME count — the disk marker is the single source of truth for attempts (a memory-seeded
    /// count would restart at 1 after a relaunch and let a permanently-poisoned key retry forever).
    /// Best-effort on disk — a write failure just means no persisted backoff, but the returned
    /// count still reflects the increment so the in-session mirror stays coherent.
    @discardableResult
    func recordFailure(for key: FileThumbnailKey) -> (attempts: Int, lastAttempt: Date) {
        let base = Self.baseName(for: key)
        let attempts = (failureState(for: key)?.attempts ?? 0) + 1
        let stamp = now()
        let epoch = Int64(stamp.timeIntervalSince1970.rounded())
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("\(attempts)\n\(epoch)".utf8).write(to: failURL(base: base), options: .atomic)
        } catch {
            // Non-actionable: a marker that didn't land just means no persisted backoff next launch.
        }
        return (attempts, stamp)
    }

    /// Allocated size of every cached file (images + `.dur`/`.failures` sidecars), for a "Clear Cache"
    /// readout. 0 when the directory doesn't exist yet (no file server browsed yet) or can't be listed.
    func totalSize() -> Int64 {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey], options: [.skipsHiddenFiles]
        ) else { return 0 }
        return entries.reduce(Int64(0)) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0
            return sum + Int64(size)
        }
    }

    /// Wipes the whole cache directory (images + `.dur`/`.failures` sidecars). `store` recreates it on the
    /// next write. Re-arms the first-write sweep so a freshly-refilled cache is bounded from the next
    /// launch, and drops every failure marker so previously-undecodable files get a fresh attempt.
    func clear() {
        try? fileManager.removeItem(at: directory)
        writesSinceSweep = Self.sweepInterval
    }

    // MARK: - Sidecars

    /// The `.dur` sidecar URL for a key's base name (`<base>.dur`). Holds the source duration in
    /// whole milliseconds as decimal text.
    private func durationSidecarURL(base: String) -> URL {
        directory.appendingPathComponent("\(base).dur")
    }

    /// The failure marker URL for a key's base name (`<base>.failures`).
    private func failURL(base: String) -> URL {
        directory.appendingPathComponent("\(base).\(Self.failureExtension)")
    }

    /// Reads the duration from the base name's sidecar, or nil if it's missing/unparseable.
    private func readDuration(base: String) -> Duration? {
        guard let data = try? Data(contentsOf: durationSidecarURL(base: base)),
              let text = String(data: data, encoding: .utf8),
              let milliseconds = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              milliseconds > 0
        else { return nil }
        return .milliseconds(milliseconds)
    }

    /// Writes the duration sidecar (whole milliseconds), returning whether it reached disk. A
    /// non-positive duration or a write error yields false, and `store` then reports a nil duration
    /// so its in-memory result can't disagree with a later on-disk `existing(for:)` read.
    private func writeDuration(_ duration: Duration, base: String) -> Bool {
        let milliseconds = duration.components.seconds * 1_000
            + duration.components.attoseconds / 1_000_000_000_000_000
        guard milliseconds > 0 else { return false }
        do {
            try Data(String(milliseconds).utf8).write(to: durationSidecarURL(base: base), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Removes a base name's `.dur` sidecar if present (best-effort). Pairs with image eviction in
    /// `sweep` and clears a stale sidecar when a key is re-stored without a duration.
    private func removeDuration(base: String) {
        try? fileManager.removeItem(at: durationSidecarURL(base: base))
    }

    /// Removes a base name's failure marker if present (best-effort).
    private func removeFailure(base: String) {
        try? fileManager.removeItem(at: failURL(base: base))
    }

    private func kindURL(base: String, _ kind: ThumbnailKind) -> URL {
        directory.appendingPathComponent("\(base).\(kind.rawValue)")
    }

    private func kind(base: String) -> ThumbnailKind? {
        ThumbnailKind.allCases.first { fileManager.fileExists(atPath: kindURL(base: base, $0).path) }
    }

    private func removeKind(base: String) {
        ThumbnailKind.allCases.forEach { try? fileManager.removeItem(at: kindURL(base: base, $0)) }
    }

    /// Stamps `url`'s access date to now so a hit counts as "recently used" for `sweep()`.
    private func touchAccessDate(_ url: URL) {
        var values = URLResourceValues()
        values.contentAccessDate = now()
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    /// A failure marker whose last attempt is older than this is inert history (the provider's
    /// backoff caps at 24h) and gets swept. Without this, a marker for a file that was deleted or
    /// changed server-side would live forever: a NEW size/mtime mints a NEW base name, so the old
    /// marker is orphaned by the change, not cleared by it.
    private static let failMarkerTTL: TimeInterval = 7 * 24 * 3600

    private static let failureExtension = "failures"

    /// Bounded-LRU eviction plus failure-marker hygiene. Lists the cache directory once for size + access
    /// time; if the total exceeds `sizeCapBytes`, deletes least-recently-accessed IMAGE files until
    /// under `trimTargetBytes`. Access time is meaningful because `existing` stamps it on every hit.
    /// Independently drops failure markers past `failMarkerTTL` — a still-failing file re-records
    /// (refreshing its stamp), so only abandoned markers age out. Best-effort: a transient
    /// list/remove failure just defers to the next sweep.
    private func sweep() {
        let keys: [URLResourceKey] = [.contentAccessDateKey, .totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return }

        var files: [CachedImage] = []
        let sweptAt = now()
        for entry in entries {
            // Images (heic + legacy png) are the eviction units; `.dur`/`.failures` sidecars are tiny
            // and ride their image out (below), so they're neither counted toward the cap nor evicted
            // on their own — except an EXPIRED failure marker, dropped here so never-stored keys'
            // markers can't accumulate forever.
            // Builds that checked frames for decoder filler marked posters with an empty `.art`, and
            // builds that grabbed frames through AVFoundation marked the files it could not read
            // with a `.fail`. Neither is read any more.
            if entry.pathExtension == "art" || entry.pathExtension == "fail" {
                try? fileManager.removeItem(at: entry)
                continue
            }
            if entry.pathExtension == Self.failureExtension {
                if let stamp = failMarkerStamp(at: entry), sweptAt.timeIntervalSince(stamp) > Self.failMarkerTTL {
                    try? fileManager.removeItem(at: entry)
                }
                continue
            }
            guard Self.imageExtensions.contains(entry.pathExtension) else { continue }
            guard let values = try? entry.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            files.append(CachedImage(
                url: entry, size: Int64(values.totalFileAllocatedSize ?? 0),
                accessed: values.contentAccessDate ?? .distantPast))
        }

        // Each image takes its sidecars with it.
        for file in Self.evictions(of: files) where (try? fileManager.removeItem(at: file.url)) != nil {
            let base = (file.url.lastPathComponent as NSString).deletingPathExtension
            removeDuration(base: base)
            removeFailure(base: base)
            removeKind(base: base)
        }
    }

    struct CachedImage: Equatable {
        let url: URL
        let size: Int64
        let accessed: Date
    }

    /// The images a sweep deletes: none while the cache is within `sizeCapBytes`, else the least
    /// recently accessed until what is left is within `trimTargetBytes`.
    static func evictions(of images: [CachedImage]) -> [CachedImage] {
        let total = images.reduce(0) { $0 + $1.size }
        guard total > sizeCapBytes else { return [] }
        let oldestFirst = images.sorted { $0.accessed < $1.accessed }
        let kept = oldestFirst.reduce(into: (left: total, evicted: [CachedImage]())) { sweep, image in
            guard sweep.left > trimTargetBytes else { return }
            sweep.left -= image.size
            sweep.evicted.append(image)
        }
        return kept.evicted
    }

    /// `<sha256(serverID + share + path)>-<size>-<mtimeEpoch>` — the shared base name for a key's
    /// image + `.dur` + `.failures` files. Hashing the server id, the share, and the path keeps two
    /// shares' (or two servers') identical relative paths in distinct cache files; the size +
    /// modification-date suffix means a changed file never collides with its own stale entry. The NUL
    /// separator can't appear in a host id, a share name, or a filename, so the digest input is
    /// unambiguous.
    ///
    /// Prefixed with a digest of the server id, so removing a server finds its files.
    static func baseName(for key: FileThumbnailKey) -> String {
        serverPrefix(key.serverID) + unprefixedBaseName(for: key)
    }

    private static func serverPrefix(_ serverID: String) -> String {
        String(Data(serverID.utf8).sha256Hex.prefix(16)) + "_"
    }

    /// The name thumbnails had before it carried the server. Still read, so an existing cache is
    /// not regenerated over the network.
    private static func unprefixedBaseName(for key: FileThumbnailKey) -> String {
        let hash = Data("\(key.serverID)\u{0}\(key.share)\u{0}\(key.path)".utf8).sha256Hex
        let mtime = key.modifiedAt.map { String(Int64($0.timeIntervalSince1970.rounded())) } ?? "na"
        return "\(hash)-\(key.size)-\(mtime)"
    }
}
