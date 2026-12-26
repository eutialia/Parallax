import CoreGraphics
import Foundation
import Observation
import ParallaxCore

/// The scene preview card shown above the scrub playhead during a continuous scrub.
/// `image` is nil while the first frame is loading so the view can reserve a dark card at the
/// video's aspect ratio without popping in height.
public nonisolated struct ScrubPreview: Equatable, Sendable {
    public let aspectRatio: Double
    public let image: CGImage?

    public init(aspectRatio: Double, image: CGImage? = nil) {
        self.aspectRatio = aspectRatio
        self.image = image
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.aspectRatio == rhs.aspectRatio && lhs.image === rhs.image
    }
}

/// Small bounded least-recently-used map for session-scoped preview caches.
private struct LRU<Key: Hashable, Value> {
    private let capacity: Int
    private var values: [Key: Value] = [:]
    private var order: [Key] = []

    init(capacity: Int) {
        self.capacity = capacity
    }

    mutating func get(_ key: Key) -> Value? {
        guard let value = values[key] else { return nil }
        touch(key)
        return value
    }

    mutating func set(_ value: Value, for key: Key) {
        values[key] = value
        touch(key)
        while order.count > capacity {
            let evicted = order.removeFirst()
            values.removeValue(forKey: evicted)
        }
    }

    mutating func removeAll() {
        values.removeAll()
        order.removeAll()
    }

    private mutating func touch(_ key: Key) {
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
        }
        order.append(key)
    }
}

/// Loads, crops, and caches scrub-preview thumbnails for the playing item, keeping at most one
/// fetch or decode in flight (latest-wins) and cancelling immediately when a scrub ends.
@Observable
@MainActor
final class ScrubPreviewLoader {
    /// Quiet settle period after playback begins before background warm-up caches the current
    /// position's preview frame so startup latency and brief opens pay zero cost.
    public nonisolated static let warmupDelay: Duration = .milliseconds(1500)

    private(set) var current: ScrubPreview?

    private enum Source {
        case jellyfin(
            itemID: ItemID,
            mediaSourceID: String,
            sets: [TrickplayInfo],
            fetchTile: @Sendable (_ width: Int, _ index: Int) async throws -> Data?
        )
        case file(
            aspectRatio: Double,
            supportsWarmup: Bool,
            bucket: @Sendable (Duration) -> Int64,
            frame: @Sendable (Duration) async -> CGImage?
        )
    }

    private struct TileKey: Hashable {
        let width: Int
        let tileIndex: Int
    }

    private enum FrameKey: Hashable {
        case jellyfin(width: Int, index: Int)
        case file(Int64)
    }

    private struct Request {
        let seq: UInt64
        let time: Duration
        let targetPixelHeight: Int
    }

    /// Cap Jellyfin trickplay selection width so a 10×10 sprite sheet stays bounded during decode.
    private nonisolated static let maxTrickplayPixelWidth = 640
    /// Up to 8 compressed Jellyfin sprite sheets (~1–2 MB total JPEG bytes) for zero-network
    /// revisits without retaining decoded full-sheet bitmaps between scrubs.
    private static let maxCachedJellyfinSheets = 8
    /// Up to 48 standalone preview bitmaps (~11 MB for 320×180 Jellyfin cells, up to ~35 MB for
    /// 569×320 file-share keyframes).
    private static let maxCachedFrames = 48

    private var source: Source?
    /// A source is installed, so a frame can be read at any time: trickplay, or the share's file.
    var offersFrames: Bool { source != nil }
    @ObservationIgnored private var active = false
    @ObservationIgnored private var sessionID: UInt64 = 0
    @ObservationIgnored private var scrubGeneration: UInt64 = 0
    @ObservationIgnored private var requestSeq: UInt64 = 0
    /// Highest `requestSeq` whose image is currently shown in `current` during this scrub.
    /// Checking `request.seq > displayedSeq` (instead of `== requestSeq`) lets a continuous 60 Hz
    /// drag publish every decoded frame progressively instead of staying blank while the finger
    /// keeps moving, while still preventing a slow response from overwriting a newer cache hit.
    @ObservationIgnored private var displayedSeq: UInt64 = 0
    @ObservationIgnored private var pendingRequest: Request?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var workerID: UInt64 = 0
    @ObservationIgnored private var warmupTask: Task<Void, Never>?
    @ObservationIgnored private var didScheduleWarmup = false

    /// In-flight Jellyfin sprite-sheet loads keyed by tile so concurrent chapter cards and scrubs
    /// share one HTTP fetch and JPEG decode, cancelling it as soon as the last waiter cancels.
    private final class InFlightSheet {
        var task: Task<CGImage?, Never>?
        var waiters: [UUID: CheckedContinuation<CGImage?, Never>] = [:]
    }

    @ObservationIgnored private var inFlightSheets: [TileKey: InFlightSheet] = [:]
    /// Serializes `.file` chapter-card frame decodes (max 1 in flight) so opening the Chapters
    /// shelf doesn't flood live playback or SMB with concurrent decodes.
    @ObservationIgnored private var fileStillRunning = false
    @ObservationIgnored private var fileStillQueue: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    /// Compressed Jellyfin sprite-sheet bytes cached per session.
    @ObservationIgnored private var jellyfinTileData = LRU<TileKey, Data>(capacity: maxCachedJellyfinSheets)
    /// Single decoded sprite sheet kept warm ONLY during an active scrub so dragging cell-to-cell
    /// inside one sheet never re-decodes its JPEG. Cleared immediately in `end()` and `reset()`.
    @ObservationIgnored private var activeSheet: (key: TileKey, image: CGImage)?
    /// Unified standalone bitmap cache (independent cropped Jellyfin cells and file keyframes).
    @ObservationIgnored private var frames = LRU<FrameKey, CGImage>(capacity: maxCachedFrames)
    /// Tiles and file buckets that returned nil in this session, suppressed to avoid spamming the
    /// server or share on every drag tick over a 404 tile or empty stretch.
    @ObservationIgnored private var failedTiles: Set<TileKey> = []
    @ObservationIgnored private var failedBuckets: Set<Int64> = []

    isolated deinit {
        worker?.cancel()
        warmupTask?.cancel()
        cancelAllInFlightSheets()
        cancelQueuedFileStills()
    }

    /// Installs a Jellyfin trickplay source for `(itemID, mediaSourceID)`. Keeps cached tiles when
    /// the same item, media source, and manifest are re-installed (such as a track-switch reload).
    func configureJellyfin(
        itemID: ItemID,
        mediaSourceID: String,
        sets: [TrickplayInfo],
        fetchTile: @escaping @Sendable (_ width: Int, _ index: Int) async throws -> Data?
    ) {
        if case .jellyfin(let existingItem, let existingSource, let existingSets, _) = source,
           existingItem == itemID, existingSource == mediaSourceID, existingSets == sets {
            return
        }
        reset()
        guard !sets.isEmpty else { return }
        source = .jellyfin(itemID: itemID, mediaSourceID: mediaSourceID, sets: sets, fetchTile: fetchTile)
    }

    /// Installs a file-share preview source (bridged or direct-play `MediaDelivery`).
    func configureFile(
        aspectRatio: Double,
        supportsWarmup: Bool,
        bucket: @escaping @Sendable (Duration) -> Int64,
        frame: @escaping @Sendable (Duration) async -> CGImage?
    ) {
        reset()
        let safeAspect = aspectRatio.isFinite && aspectRatio > 0 ? aspectRatio : (16.0 / 9.0)
        source = .file(aspectRatio: safeAspect, supportsWarmup: supportsWarmup, bucket: bucket, frame: frame)
    }

    /// Schedules a one-shot low-priority warm-up for the current playback position after
    /// `warmupDelay` so the very first scrub starts with an image already cached instead of a
    /// blank card. Runs only for Jellyfin trickplay and bridged files (whose current cluster is
    /// already hot in `SessionBlockCache`); skipped for direct-play files to avoid eager
    /// `AVAssetImageGenerator` setup when the user never scrubs.
    func scheduleWarmup(
        at position: @escaping @MainActor () -> Duration?,
        targetPixelHeight: @escaping @MainActor () -> Int,
        on clock: any Clock<Duration>
    ) {
        guard !didScheduleWarmup, !active, let source else { return }
        switch source {
        case .jellyfin:
            break
        case .file(_, let supportsWarmup, _, _):
            guard supportsWarmup else { return }
        }
        didScheduleWarmup = true
        let startedSession = sessionID
        warmupTask?.cancel()
        warmupTask = Task(priority: .utility) { [weak self] in
            do { try await clock.sleep(for: Self.warmupDelay) } catch { return }
            guard let self, !Task.isCancelled, !self.active, self.sessionID == startedSession else { return }
            guard let time = position() else { return }
            let height = targetPixelHeight()
            await self.runWarmup(at: time, targetPixelHeight: height, startedSession: startedSession)
        }
    }

    /// Updates the continuous-scrub preview toward `time`. Cache hits publish synchronously;
    /// misses seed with a warmed frame from `playbackPosition` when available (avoiding an initial
    /// dark flash) and enter the single-flight latest-wins loop.
    func update(to time: Duration, playbackPosition: Duration? = nil, targetPixelHeight: Int) {
        guard let source else {
            current = nil
            return
        }
        warmupTask?.cancel()
        warmupTask = nil
        active = true
        requestSeq &+= 1
        let seq = requestSeq

        switch source {
        case .jellyfin(_, _, let sets, _):
            guard let info = Self.selectInfo(from: sets, targetPixelHeight: targetPixelHeight) else {
                current = nil
                return
            }
            let cell = info.cell(atSeconds: Self.seconds(of: time))
            let frameKey = FrameKey.jellyfin(width: info.width, index: cell.thumbnailIndex)
            let tileKey = TileKey(width: info.width, tileIndex: cell.tileIndex)

            if let cached = frames.get(frameKey) {
                pendingRequest = nil
                displayedSeq = seq
                current = ScrubPreview(aspectRatio: info.aspectRatio, image: cached)
                return
            }
            if let sheet = activeSheet, sheet.key == tileKey,
               let extracted = Self.extractCell(cell, from: sheet.image) {
                frames.set(extracted, for: frameKey)
                pendingRequest = nil
                displayedSeq = seq
                current = ScrubPreview(aspectRatio: info.aspectRatio, image: extracted)
                return
            }
            if current == nil {
                let seed = cachedJellyfinFrame(near: playbackPosition, info: info)
                current = ScrubPreview(aspectRatio: info.aspectRatio, image: seed)
            }
            guard !failedTiles.contains(tileKey) else { return }
            enqueue(Request(seq: seq, time: time, targetPixelHeight: targetPixelHeight))

        case .file(let aspectRatio, _, let bucket, _):
            let bucketKey = bucket(time)
            let frameKey = FrameKey.file(bucketKey)
            if let cached = frames.get(frameKey) {
                pendingRequest = nil
                displayedSeq = seq
                let ratio = cached.height > 0 ? Double(cached.width) / Double(cached.height) : aspectRatio
                current = ScrubPreview(aspectRatio: ratio, image: cached)
                return
            }
            if current == nil {
                let seed = playbackPosition.flatMap { frames.get(.file(bucket($0))) }
                let ratio = seed.flatMap { $0.height > 0 ? Double($0.width) / Double($0.height) : nil } ?? aspectRatio
                current = ScrubPreview(aspectRatio: ratio, image: seed)
            }
            guard !failedBuckets.contains(bucketKey) else { return }
            enqueue(Request(seq: seq, time: time, targetPixelHeight: targetPixelHeight))
        }
    }

    /// Ends the active scrub gesture: clears the displayed card, releases the decoded active
    /// sprite sheet, and cancels any in-flight work while keeping the session cache warm.
    func end() {
        active = false
        scrubGeneration &+= 1
        displayedSeq = 0
        pendingRequest = nil
        activeSheet = nil
        worker?.cancel()
        worker = nil
        workerID &+= 1
        current = nil
    }

    /// Tears down the item's preview state and drops every cached sheet, frame, and failure mark.
    func reset() {
        end()
        warmupTask?.cancel()
        warmupTask = nil
        didScheduleWarmup = false
        sessionID &+= 1
        source = nil
        cancelAllInFlightSheets()
        cancelQueuedFileStills()
        jellyfinTileData.removeAll()
        frames.removeAll()
        failedTiles.removeAll()
        failedBuckets.removeAll()
    }

    /// The frame at `time`, for a picture that is not a scrub's: a chapter card. It shares the
    /// scrub's caches, so a frame either one read is there for the other.
    func still(at time: Duration, targetPixelHeight: Int) async -> CGImage? {
        let startedSession = sessionID
        switch source {
        case .jellyfin(_, _, let sets, let fetchTile)?:
            guard let info = Self.selectInfo(from: sets, targetPixelHeight: targetPixelHeight) else { return nil }
            let cell = info.cell(atSeconds: Self.seconds(of: time))
            let frameKey = FrameKey.jellyfin(width: info.width, index: cell.thumbnailIndex)
            if let cached = frames.get(frameKey) { return cached }
            let tileKey = TileKey(width: info.width, tileIndex: cell.tileIndex)
            guard !failedTiles.contains(tileKey),
                  let sheet = await loadSheet(for: tileKey, fetchTile: fetchTile, startedSession: startedSession),
                  !Task.isCancelled, sessionID == startedSession,
                  let extracted = await Self.extractCellAsync(cell, from: sheet),
                  !Task.isCancelled, sessionID == startedSession
            else { return nil }
            frames.set(extracted, for: frameKey)
            return extracted

        case .file(_, _, let bucket, let frame)?:
            let bucketKey = bucket(time)
            if let cached = frames.get(.file(bucketKey)) { return cached }
            guard !failedBuckets.contains(bucketKey) else { return nil }
            guard await acquireFileStillSlot() else { return nil }
            defer { releaseFileStillSlot() }
            guard !Task.isCancelled, sessionID == startedSession else { return nil }
            if let cached = frames.get(.file(bucketKey)) { return cached }
            guard !failedBuckets.contains(bucketKey) else { return nil }
            let decoded = await frame(time)
            guard !Task.isCancelled, sessionID == startedSession else { return nil }
            if let decoded {
                frames.set(decoded, for: .file(bucketKey))
            } else {
                failedBuckets.insert(bucketKey)
            }
            return decoded

        case nil:
            return nil
        }
    }

    // MARK: - Background warm-up

    private func runWarmup(at time: Duration, targetPixelHeight: Int, startedSession: UInt64) async {
        switch source {
        case .jellyfin(_, _, let sets, let fetchTile)?:
            guard let info = Self.selectInfo(from: sets, targetPixelHeight: targetPixelHeight) else { return }
            let cell = info.cell(atSeconds: Self.seconds(of: time))
            let frameKey = FrameKey.jellyfin(width: info.width, index: cell.thumbnailIndex)
            let tileKey = TileKey(width: info.width, tileIndex: cell.tileIndex)
            guard frames.get(frameKey) == nil, !failedTiles.contains(tileKey) else { return }
            guard let sheet = await loadSheet(for: tileKey, fetchTile: fetchTile, startedSession: startedSession),
                  !Task.isCancelled, !active, sessionID == startedSession
            else { return }
            if let extracted = await Self.extractCellAsync(cell, from: sheet),
               !Task.isCancelled, sessionID == startedSession {
                frames.set(extracted, for: frameKey)
            }

        case .file(_, let supportsWarmup, let bucket, let frame)?:
            guard supportsWarmup else { return }
            let bucketKey = bucket(time)
            let frameKey = FrameKey.file(bucketKey)
            guard frames.get(frameKey) == nil, !failedBuckets.contains(bucketKey) else { return }
            if let decoded = await frame(time),
               !Task.isCancelled, sessionID == startedSession {
                frames.set(decoded, for: frameKey)
            }

        case nil:
            return
        }
    }

    private func cachedJellyfinFrame(near position: Duration?, info: TrickplayInfo) -> CGImage? {
        guard let position else { return nil }
        let cell = info.cell(atSeconds: Self.seconds(of: position))
        return frames.get(.jellyfin(width: info.width, index: cell.thumbnailIndex))
    }

    // MARK: - Single-flight worker

    private func enqueue(_ request: Request) {
        pendingRequest = request
        guard worker == nil else { return }
        workerID &+= 1
        let id = workerID
        worker = Task(priority: .userInitiated) { [weak self] in
            await self?.drain(workerID: id)
        }
    }

    private func drain(workerID myID: UInt64) async {
        defer {
            if self.workerID == myID {
                worker = nil
            }
        }
        let startedSession = sessionID
        let startedScrub = scrubGeneration

        while let request = pendingRequest {
            pendingRequest = nil
            guard active, sessionID == startedSession, scrubGeneration == startedScrub, !Task.isCancelled else {
                return
            }
            switch source {
            case .jellyfin(_, _, let sets, let fetchTile)?:
                guard let info = Self.selectInfo(from: sets, targetPixelHeight: request.targetPixelHeight)
                else { continue }
                let cell = info.cell(atSeconds: Self.seconds(of: request.time))
                let frameKey = FrameKey.jellyfin(width: info.width, index: cell.thumbnailIndex)
                let tileKey = TileKey(width: info.width, tileIndex: cell.tileIndex)

                let cellImage: CGImage?
                if let cached = frames.get(frameKey) {
                    cellImage = cached
                } else if failedTiles.contains(tileKey) {
                    cellImage = nil
                } else if let sheet = await loadSheet(for: tileKey, fetchTile: fetchTile,
                                                      startedSession: startedSession) {
                    guard active, sessionID == startedSession, scrubGeneration == startedScrub, !Task.isCancelled
                    else { return }
                    activeSheet = (tileKey, sheet)
                    if let extracted = await Self.extractCellAsync(cell, from: sheet) {
                        frames.set(extracted, for: frameKey)
                        cellImage = extracted
                    } else {
                        cellImage = nil
                    }
                } else {
                    cellImage = nil
                }
                guard active, sessionID == startedSession, scrubGeneration == startedScrub, !Task.isCancelled
                else { return }
                if request.seq > displayedSeq, let cellImage {
                    displayedSeq = request.seq
                    current = ScrubPreview(aspectRatio: info.aspectRatio, image: cellImage)
                }

            case .file(let aspectRatio, _, let bucket, let frame)?:
                let bucketKey = bucket(request.time)
                let frameKey = FrameKey.file(bucketKey)
                let image: CGImage?
                if let cached = frames.get(frameKey) {
                    image = cached
                } else if failedBuckets.contains(bucketKey) {
                    image = nil
                } else {
                    let decoded = await frame(request.time)
                    guard !Task.isCancelled, sessionID == startedSession else { return }
                    if let decoded {
                        frames.set(decoded, for: frameKey)
                        image = decoded
                    } else {
                        failedBuckets.insert(bucketKey)
                        image = nil
                    }
                }
                guard active, sessionID == startedSession, scrubGeneration == startedScrub, !Task.isCancelled
                else { return }
                if request.seq > displayedSeq, let image {
                    displayedSeq = request.seq
                    let ratio = image.height > 0 ? Double(image.width) / Double(image.height) : aspectRatio
                    current = ScrubPreview(aspectRatio: ratio, image: image)
                }

            case nil:
                return
            }
        }
    }

    private func loadSheet(
        for key: TileKey,
        fetchTile: @escaping @Sendable (_ width: Int, _ index: Int) async throws -> Data?,
        startedSession: UInt64
    ) async -> CGImage? {
        if let activeSheet, activeSheet.key == key {
            return activeSheet.image
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || sessionID != startedSession {
                    continuation.resume(returning: nil)
                    return
                }
                let entry: InFlightSheet
                if let existing = inFlightSheets[key] {
                    entry = existing
                } else {
                    entry = startSheetLoad(for: key, fetchTile: fetchTile, startedSession: startedSession)
                    inFlightSheets[key] = entry
                }
                entry.waiters[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelSheetWaiter(waiterID, for: key)
            }
        }
    }

    private func startSheetLoad(
        for key: TileKey,
        fetchTile: @escaping @Sendable (_ width: Int, _ index: Int) async throws -> Data?,
        startedSession: UInt64
    ) -> InFlightSheet {
        let entry = InFlightSheet()
        entry.task = Task<CGImage?, Never> { [weak self] in
            guard let self else { return nil }
            let result = await self.fetchAndDecodeSheet(for: key, fetchTile: fetchTile, startedSession: startedSession)
            self.finishSheetLoad(entry, for: key, image: result)
            return result
        }
        return entry
    }

    private func fetchAndDecodeSheet(
        for key: TileKey,
        fetchTile: @Sendable (_ width: Int, _ index: Int) async throws -> Data?,
        startedSession: UInt64
    ) async -> CGImage? {
        let data: Data
        if let cachedData = jellyfinTileData.get(key) {
            data = cachedData
        } else {
            let fetched: Data?
            do {
                fetched = try await fetchTile(key.width, key.tileIndex)
            } catch {
                // The connection failed, so the server may still have it: the next look asks again.
                return nil
            }
            guard !Task.isCancelled, sessionID == startedSession else { return nil }
            guard let fetched else {
                failedTiles.insert(key)
                return nil
            }
            jellyfinTileData.set(fetched, for: key)
            data = fetched
        }
        let decoded = await Self.decodeImage(from: data)
        guard !Task.isCancelled, sessionID == startedSession else { return nil }
        if decoded == nil {
            failedTiles.insert(key)
        }
        return decoded
    }

    private func finishSheetLoad(_ entry: InFlightSheet, for key: TileKey, image: CGImage?) {
        if inFlightSheets[key] === entry {
            inFlightSheets.removeValue(forKey: key)
        }
        let waiters = entry.waiters
        entry.waiters.removeAll()
        for continuation in waiters.values {
            continuation.resume(returning: image)
        }
    }

    private func cancelSheetWaiter(_ waiterID: UUID, for key: TileKey) {
        guard let entry = inFlightSheets[key],
              let continuation = entry.waiters.removeValue(forKey: waiterID)
        else { return }
        continuation.resume(returning: nil)
        if entry.waiters.isEmpty {
            inFlightSheets.removeValue(forKey: key)
            entry.task?.cancel()
        }
    }

    private func cancelAllInFlightSheets() {
        let entries = Array(inFlightSheets.values)
        inFlightSheets.removeAll()
        for entry in entries {
            entry.task?.cancel()
            let waiters = entry.waiters
            entry.waiters.removeAll()
            for continuation in waiters.values {
                continuation.resume(returning: nil)
            }
        }
    }

    private func acquireFileStillSlot() async -> Bool {
        if !fileStillRunning {
            fileStillRunning = true
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if !fileStillRunning {
                    fileStillRunning = true
                    continuation.resume(returning: true)
                    return
                }
                fileStillQueue.append((id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelQueuedFileStill(waiterID)
            }
        }
    }

    private func releaseFileStillSlot() {
        if !fileStillQueue.isEmpty {
            let next = fileStillQueue.removeFirst()
            next.continuation.resume(returning: true)
        } else {
            fileStillRunning = false
        }
    }

    private func cancelQueuedFileStill(_ waiterID: UUID) {
        guard let index = fileStillQueue.firstIndex(where: { $0.id == waiterID }) else { return }
        let removed = fileStillQueue.remove(at: index)
        removed.continuation.resume(returning: false)
    }

    private func cancelQueuedFileStills() {
        let queued = fileStillQueue
        fileStillQueue.removeAll()
        for entry in queued {
            entry.continuation.resume(returning: false)
        }
    }

    // MARK: - Helpers

    private nonisolated static func selectInfo(
        from sets: [TrickplayInfo], targetPixelHeight: Int
    ) -> TrickplayInfo? {
        guard let sample = sets.first else { return nil }
        let clampedHeight = max(1, targetPixelHeight)
        let targetWidth = min(
            max(1, Int((Double(clampedHeight) * sample.aspectRatio).rounded())),
            maxTrickplayPixelWidth
        )
        return TrickplayInfo.selectBest(from: sets, targetPixelWidth: targetWidth)
    }

    @concurrent private nonisolated static func decodeImage(from data: Data) async -> CGImage? {
        ImageTranscode.decodeImage(from: data)
    }

    @concurrent private nonisolated static func extractCellAsync(
        _ cell: TrickplayInfo.TileCell, from sheet: CGImage
    ) async -> CGImage? {
        extractCell(cell, from: sheet)
    }

    private nonisolated static func extractCell(_ cell: TrickplayInfo.TileCell, from sheet: CGImage) -> CGImage? {
        ImageTranscode.extractCell(
            from: sheet,
            in: CGRect(
                x: cell.pixelOriginX, y: cell.pixelOriginY,
                width: cell.pixelWidth, height: cell.pixelHeight
            )
        )
    }

    private nonisolated static func seconds(of time: Duration) -> Double {
        let value = Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18
        return value.isFinite && value > 0 ? value : 0
    }
}
