import Foundation
import ParallaxCore
import ParallaxJellyfin
import ParallaxFileBrowse
import ParallaxPlayback
import OSLog

private let logger = Logger(subsystem: "Parallax", category: "FilePlaybackResolver")

/// Turns a browsed file-server `Item` into a ready-to-play `FilePlaybackItem`: decodes the `ItemID` back
/// into a share path, reads the password from the Keychain, matches sidecar subtitles and
/// starts the local server AVPlayer reads the file through. A subtitle failure is not fatal;
/// the video plays without them.
public struct FilePlaybackResolver {
    let serverStore: ServerStore
    /// The app's one connection pool. The sidecar-subtitle lister, the container probe and the
    /// sidecar-subtitle fetch all borrow from it instead of standing up a fresh session per
    /// resolve.
    let connections: FileShares
    let resumeStore: FileResumeStore
    /// Keeps the picture where a film was stopped as its tile.
    let artworkProvider: MediaArtworkProvider
    /// The delivery's probe deadline sleeps on it.
    let clock: any Clock<Duration>
    /// Its `avPlayer` support decides which probed files AVPlayer can read as they are.
    let deviceProfileBuilder: DeviceProfileBuilder
    /// Records live file-probe RTT & throughput per server for dynamic startup buffering.
    let linkQuality: ServerLinkQuality

    /// Throws `AppError.source(.notFound)` if the `ItemID` wasn't minted by
    /// `FileSource.itemID(share:path:)`, the `Unplayable` reason's `AppError` when AVPlayer
    /// cannot play the file, and the read failure's `AppError` when the file could not be probed.
    /// When `directoryEntries` is provided (from an already-browsed folder), sidecar subtitles are
    /// matched in memory without a second directory listing round trip.
    public func resolve(
        _ item: Item,
        ref: FileServerRef,
        directoryEntries: [FileEntry]? = nil
    ) async throws -> FilePlaybackItem {
        let ctx = try await FileSourceResolver.context(for: item, ref: ref, serverStore: serverStore)
        let share = ctx.share(ref, on: connections)
        let (directory, filename) = splitPath(ctx.path)
        // No file server holds progress, so the offset comes from the on-device store.
        let resumeKey = FileResumeKey(server: ref.id, item: item.id)

        // When the caller hands over the folder's listing, match sidecars in memory (zero network
        // I/O). Otherwise: WebDAV multiplexes HTTP requests so sidecar listing and video probe
        // overlap with no extra sign-in, while SMB finishes its sidecar list first so the video
        // reader reuses the single warm pooled connection.
        async let startTime = resumeStore.resumeTime(for: resumeKey)
        async let device = deviceProfileBuilder.build()

        let subtitleURLs: [Int: URL]
        let subtitleLabels: [Int: String]
        let delivery: FileDelivery

        if let directoryEntries {
            let matches = SidecarSubtitleFinder.subtitles(for: filename, in: directory, entries: directoryEntries)
            (subtitleURLs, subtitleLabels) = Self.formatSidecars(matches, shareName: ctx.share)
            delivery = try await startDelivery(share: share, ctx: ctx, filename: filename, device: await device)
        } else {
            switch ref.data {
            case .webdav:
                async let sidecars = Self.resolveSidecarSubtitles(
                    share: share, shareName: ctx.share, path: ctx.path, directory: directory, filename: filename)
                delivery = try await startDelivery(share: share, ctx: ctx, filename: filename, device: await device)
                (subtitleURLs, subtitleLabels) = await sidecars
            case .smb:
                (subtitleURLs, subtitleLabels) = await Self.resolveSidecarSubtitles(
                    share: share, shareName: ctx.share, path: ctx.path, directory: directory, filename: filename)
                delivery = try await startDelivery(share: share, ctx: ctx, filename: filename, device: await device)
            }
        }
        let resolvedStartTime = await startTime
        if let sample = delivery.linkSample {
            linkQuality.record(sample, for: ref.id.rawValue)
        }

        return FilePlaybackItem(
            resumeKey: resumeKey,
            url: delivery.url,
            title: item.displayTitle,
            startTime: resolvedStartTime,
            subtitleURLs: subtitleURLs,
            subtitleLabels: subtitleLabels,
            fileSubtitles: delivery.subtitles,
            chapters: delivery.chapters,
            delivery: delivery.facts,
            bridgeActivity: { await delivery.bridgeActivity() },
            emptyStretches: { delivery.emptyStretches },
            previewAspectRatio: delivery.previewAspectRatio,
            displayHint: delivery.displayHint,
            linkQuality: linkQuality.snapshot(for: ref.id.rawValue),
            estimatedBitrateBitsPerSecond: delivery.estimatedBitrateBitsPerSecond,
            previewBucket: { delivery.previewBucket(for: $0) },
            previewFrame: { await delivery.previewFrame(at: $0) },
            keepResumeFrame: { [artworkProvider] seconds in
                await artworkProvider.keepResumeFrame(of: item, ref: ref, at: seconds) {
                    await delivery.previewFrame(at: .seconds(seconds), within: $0)
                }
            },
            cleanup: { await delivery.stop(discardingConnection: true) }
        )
    }

    private func startDelivery(
        share: any FileShare, ctx: FileSourceContext, filename: String, device: DeviceCapabilities
    ) async throws -> FileDelivery {
        do {
            return try await FileDelivery.start(
                reader: share.open(ctx.path),
                fileName: filename,
                support: device.avPlayer, showsHDR: !device.hdr.isEmpty, clock: clock)
        } catch let reason as Unplayable {
            logger.notice("SMB file unplayable: \(String(describing: reason), privacy: .public) for \(ctx.path, privacy: .public)")
            throw reason.appError
        } catch FileDelivery.ProbeFailure.timedOut(let transportFault) {
            logger.warning("SMB probe timed out for \(ctx.path, privacy: .public) transportFault=\(transportFault)")
            throw AppError.source(.connectionLost)
        } catch FileDelivery.ProbeFailure.unreadable(let underlying, _) {
            throw FileSource.mapReadError(underlying, share: ctx.share, path: ctx.path)
        }
    }

    private static func resolveSidecarSubtitles(
        share: any FileShare, shareName: String, path: String, directory: String, filename: String
    ) async -> ([Int: URL], [Int: String]) {
        do {
            let matches = try await SidecarSubtitleFinder(share: share).subtitles(for: filename, in: directory)
            return formatSidecars(matches, shareName: shareName)
        } catch is CancellationError {
            return ([:], [:])
        } catch {
            logger.warning("SMB subtitle resolution failed for \(path, privacy: .public): \(error, privacy: .public)")
            return ([:], [:])
        }
    }

    private static func formatSidecars(
        _ matches: [SidecarSubtitle], shareName: String
    ) -> ([Int: URL], [Int: String]) {
        // Label, then filename: loosened matching can emit colliding labels (several
        // "Default" subs), and a label-only sort would leave the index-to-URL map depending
        // on the lister's enumeration order.
        let sorted = matches.sorted { ($0.label, $0.path) < ($1.label, $1.path) }
        let urls = Dictionary(uniqueKeysWithValues: sorted.enumerated().map {
            ($0.offset, ShareFileURL.make(share: shareName, path: $0.element.path))
        })
        let labels = Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($0.offset, $0.element.label) })
        return (urls, labels)
    }

    /// Fetches the bytes of a sidecar subtitle `resolve` named by a `ShareFileURL`, for the
    /// client-side overlay. Reads the password from the same Keychain slot `resolve` uses, opens
    /// the file on its share, and returns up to 4 MiB (a subtitle file larger than that isn't a subtitle file). Best-effort:
    /// nil on any failure, logged at warning WITHOUT credentials (the path may be logged, matching
    /// the reader's own precedent).
    public func subtitleData(for url: URL, ref: FileServerRef) async -> Data? {
        guard let (share, path) = ShareFileURL.parse(url) else {
            logger.warning("SMB subtitle URL not decodable")
            return nil
        }
        guard let password = try? await serverStore.fileServerPassword(for: ref.id) else {
            logger.warning("SMB subtitle skipped — saved password unavailable")
            return nil
        }
        let reader = connections.share(ref.data, share, password: password).open(path)
        defer { Task { await reader.close() } }
        do {
            let size = try await reader.fileSize
            let capped = Int(min(size, 4 * 1024 * 1024))
            guard capped > 0 else { return nil }
            return try await reader.read(offset: 0, length: capped)
        } catch {
            logger.warning("SMB subtitle read failed for \(path, privacy: .public): \(error, privacy: .public)")
            return nil
        }
    }

    // MARK: - Private helpers

    /// Splits a share-relative path into (directory, filename).
    /// `"Movies/Film.mkv"` → `("Movies", "Film.mkv")`
    /// `"Film.mkv"`        → `("", "Film.mkv")`
    private func splitPath(_ path: String) -> (directory: String, filename: String) {
        guard let slashIndex = path.lastIndex(of: "/") else {
            return ("", path)
        }
        let directory = String(path[path.startIndex..<slashIndex])
        let filename  = String(path[path.index(after: slashIndex)...])
        return (directory, filename)
    }
}

extension Unplayable {
    nonisolated var appError: AppError {
        switch self {
        case .incompleteFile: .playback(.incompleteFile)
        case .container, .videoCodec, .audioCodec, .undecodedProfile, .directHazards, .refused:
            .playback(.unsupportedFormat(reason: "\(self)"))
        }
    }
}
