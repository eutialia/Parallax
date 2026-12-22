import CoreGraphics
import Foundation
import ParallaxCore
import Synchronization

/// A file on its way to AVPlayer: the URL to load, and the server behind it.
public struct MediaDelivery: Sendable {
    public let url: URL
    public let facts: DeliveryFacts
    /// The chapters the file lists, in the player's time. For a file AVPlayer opens itself this
    /// is its `chpl` list alone: a chapter track is AVPlayer's to read.
    public let chapters: [Chapter]
    /// Upright display aspect ratio (`width / height`) of the video stream, known at open.
    public let previewAspectRatio: Double?
    /// Live transport RTT and throughput observed while probing/opening this file.
    public let linkSample: LinkSample?
    /// Peak stream bitrate in bits per second when known at open (e.g. bridged files).
    public var estimatedBitrateBitsPerSecond: Double? {
        guard let peak = bridge?.plan.peakBitrate, peak > 0 else { return nil }
        return Double(peak)
    }
    private let server: LocalMediaServer
    private let bridge: BridgeSession?
    private let directPreview: DirectPreviewGenerator?
    private let clock: any Clock<Duration>

    private static let probeDeadline: Duration = .seconds(4)

    /// Native refresh rate and non-Dolby-Vision dynamic range for bridged files, so tvOS
    /// Match Content can start the HDMI switch immediately without probing the local HLS URL.
    public var displayHint: PlayableAsset.DisplayCriteriaHint? {
        guard let bridge else { return nil }
        let video = bridge.plan.video.rendition
        // Leave Dolby Vision to AVFoundation's full format-description probe.
        if video.supplementalCodec != nil || video.parameters.dolbyVisionCodec != nil {
            return nil
        }
        let codec = video.codec.lowercased()
        if codec.hasPrefix("dvh") || codec.hasPrefix("dva") {
            return nil
        }
        guard video.parameters.hasSpecifiedColorTransfer else { return nil }
        guard let rate = video.frameRate, rate.denominator > 0 else { return nil }
        let fps = Double(rate.numerator) / Double(rate.denominator)
        let range: PlayableAsset.DisplayCriteriaHint.DynamicRange = switch video.parameters.videoRange {
        case "PQ": .hdr10
        case "HLG": .hlg
        default: .sdr
        }
        return PlayableAsset.DisplayCriteriaHint(refreshRate: fps, dynamicRange: range)
    }

    /// The text subtitle streams stored in the file, in file order. Empty for a file AVPlayer
    /// opens itself, whose subtitles it lists as its own.
    public var subtitles: [EmbeddedSubtitle] { bridge?.subtitles ?? [] }

    /// The lines of one of `subtitles` read so far, in time order, then each line as the bridge
    /// first reads it. The bridge reads a line when AVPlayer fetches the pictures stored beside
    /// it, so a line that starts before a seek's target is not read until playback passes back
    /// over it. Ends when the delivery stops.
    public func lines(of subtitle: EmbeddedSubtitle.ID) -> AsyncStream<[EmbeddedSubtitleLine]> {
        guard let bridge else { return AsyncStream { $0.finish() } }
        return bridge.subtitleLines.lines(of: subtitle, from: bridge.plan.start)
    }

    /// The stretches of the video the file holds no pictures for, as the bridge has found them
    /// so far, then all of them again each time it finds one more. The bridge finds a stretch
    /// when AVPlayer fetches a segment that reaches into it. Never yields for a file AVPlayer
    /// reads as stored. Ends when the delivery stops.
    public var emptyStretches: AsyncStream<[EmptyStretch]> {
        guard let bridge else { return AsyncStream { $0.finish() } }
        return bridge.emptyStretches.stretches(from: bridge.plan.start)
    }

    /// Nil for a file AVPlayer reads as stored.
    public func bridgeActivity() async -> BridgeActivity? {
        guard let bridge else { return nil }
        return BridgeActivity(bridge.report(of: await server.records))
    }

    /// Stable cache key for the scrub preview frame covering `time`: the snapped keyframe index
    /// on bridged files, or a 2 s bucket on direct-play MP4/MOV files.
    public func previewBucket(for time: Duration) -> Int64 {
        if let bridge { return bridge.previewBucket(for: time) }
        return DirectPreviewGenerator.bucket(for: time)
    }

    /// Decodes a single SDR upright preview frame near `time` (in player time), reusing the
    /// delivery's open file handle. Returns nil when cancelled, stopped, or when no frame can be
    /// decoded at `time` (such as an empty stretch).
    public func previewFrame(at time: Duration) async -> CGImage? {
        if let bridge { return await bridge.previewFrame(at: time) }
        return await directPreview?.frame(at: time)
    }

    /// `previewFrame(at:)`, or nil once `deadline` passes on the delivery's clock. The read is
    /// left behind rather than waited for: a bridged read waits on the share and does not see
    /// cancellation, and closing the reader is what ends it.
    public func previewFrame(at time: Duration, within deadline: Duration) async -> CGImage? {
        guard case .success(let image)? = await Self.race(against: deadline, on: clock, { await previewFrame(at: time) })
        else { return nil }
        return image
    }

    /// Reading the file produced no verdict, so nothing is known about its format.
    public enum ProbeFailure: Error {
        case timedOut
        /// The reader's own error, for the caller that knows how to classify it.
        case unreadable(any Error)
    }

    /// Reads what it must of `reader` under `probeDeadline`, picks the route, and starts the
    /// server for it. A file AVPlayer opens is served as it is. A file in one of
    /// `bridgedContainers`, or an MP4 or MOV AVPlayer would not play as stored, goes through
    /// the bridge, which costs its keyframe list and its opening. A file with no index has its keyframes listed by reading
    /// it, and the deadline abandons that read only when it has passed with no packet read.
    /// `showsHDR` is whether AVPlayer shows HDR on this device now: the bridge refuses PQ video
    /// where it does not.
    ///
    /// Throws the `Unplayable` reason when the file cannot reach AVPlayer, a `ProbeFailure`
    /// when reading gave no verdict, or the server's own error when it cannot bind. The
    /// reader stays the caller's on every path: this never disconnects it.
    public static func start(
        reading reader: any RandomAccessReading,
        fileName: String,
        support: AVPlayerSupport,
        showsHDR: Bool = true,
        clock: any Clock<Duration>
    ) async throws -> MediaDelivery {
        // Bind the ephemeral local HTTP socket concurrently with the remote container probe +
        // bridge open so the listener is already ready the moment probing finishes.
        let bindTask = Task { try await LocalMediaServer.BoundListener.bind() }
        let cancelBound: () async -> Void = {
            bindTask.cancel()
            if let bound = try? await bindTask.value {
                await bound.cancel()
            }
        }
        let progress = ListingProgress()
        let routed = await race(against: probeDeadline, on: clock, restartedBy: progress) {
            try await responder(
                reading: reader, fileName: fileName, support: support, showsHDR: showsHDR,
                progress: progress, clock: clock)
        }
        guard let routed else {
            await cancelBound()
            throw ProbeFailure.timedOut
        }
        let responder: any MediaResponder
        let facts: DeliveryFacts
        let chapters: [Chapter]
        let aspectRatio: Double?
        let linkSample: LinkSample?
        do {
            (responder, facts, chapters, aspectRatio, linkSample) = try routed.get()
        } catch let reason as Unplayable {
            await cancelBound()
            throw reason
        } catch {
            await cancelBound()
            throw ProbeFailure.unreadable(error)
        }
        let bound = try await withTaskCancellationHandler {
            try await bindTask.value
        } onCancel: {
            bindTask.cancel()
        }
        let server = LocalMediaServer(responder: responder, queue: bound.queue, clock: clock)
        do {
            let url = try await server.start(using: bound)
            let bridge = responder as? BridgeSession
            return MediaDelivery(
                url: url, facts: facts, chapters: chapters, previewAspectRatio: aspectRatio,
                linkSample: linkSample, server: server, bridge: bridge,
                directPreview: bridge == nil ? DirectPreviewGenerator(url: url) : nil,
                clock: clock)
        } catch {
            await server.stop()
            throw error
        }
    }

    /// How long after an open starts a large file with no index is still sampled for more
    /// keyframes than it needs. Past it, sampling goes on only where a segment would be too
    /// large to hold.
    static let samplingTime: Duration = .milliseconds(1000)

    /// The containers AVPlayer cannot open that the bridge opens. It reads Matroska, transport
    /// streams, FLV, AVI, ASF, program streams and RealMedia in spans.
    static let bridgedContainers: Set<Container> = [.mkv, .ts, .flv, .avi, .asf, .mpegps, .rm]

    /// Whether the bridge opens a file AVPlayer cannot play for `reason`: one in a container only
    /// the bridge reads, or an MP4 or MOV with a stream AVPlayer would not decode or show as
    /// stored. The probe reads codecs, profiles and hazards from MP4 and MOV only.
    private static func bridges(_ reason: Unplayable) -> Bool {
        switch reason {
        case .container(let container?): bridgedContainers.contains(container)
        case .videoCodec, .audioCodec, .undecodedProfile: true
        case .directHazards: true
        case .incompleteFile, .container(nil), .refused: false
        }
    }

    /// The hazards the bridge plays through. It copies a stream's configuration record as it is
    /// stored, and a record with no parameter sets plays no picture. Its one init segment holds
    /// one sample description.
    private static let mendedHazards: Set<AVPlayerHazard> = [
        .inBandParameterSets, .interlacedVideo, .decodeOrderTimestamps,
    ]

    /// What serves the file. Throws an `Unplayable`, or the reader's own error.
    private static func responder(
        reading file: any RandomAccessReading, fileName: String, support: AVPlayerSupport, showsHDR: Bool,
        progress: ListingProgress, clock: some Clock<Duration>
    ) async throws -> (any MediaResponder, DeliveryFacts, [Chapter], Double?, LinkSample?) {
        let reader = ProbedReader(file, clock: clock)
        let probe = try await MediaProbe.probe(reader)
        reader.stopKeeping()
        let unmended = probe.avPlayerHazards.subtracting(mendedHazards)
        switch DirectPlay.verdict(for: probe, support: support) {
        // The bridge copies a stream as it is stored, so it would carry the hazard to AVPlayer.
        case .unplayable where !unmended.isEmpty:
            throw Unplayable.directHazards(unmended)
        case .unplayable(let reason) where bridges(reason):
            do {
                let opening = clock.now
                let samplingEnd = opening.advanced(by: samplingTime)
                let session = try await BridgeSession.open(
                    reader, support: support, showsHDR: showsHDR,
                    listing: KeyframeListing(progress: progress) { clock.now >= samplingEnd },
                    decodeOrderShowTimes: probe.decodeOrderShowTimes, clock: clock)
                let milliseconds = Int((opening.duration(to: clock.now) / .milliseconds(1)).rounded())
                BridgeReport.log.notice(
                    "bridge: opened in \(milliseconds) ms, \(session.keyframes.count) keyframes, "
                        + "\(session.report(of: []).bytesFetched >> 10) KB read")
                return (session, DeliveryFacts(bridging: session.plan, because: reason), session.chapters,
                        session.previewAspectRatio, reader.linkSample)
            } catch let refusal as BridgeRefusal {
                throw Unplayable.refused(refusal)
            }
        case .unplayable(let reason):
            throw reason
        case .direct(let container):
            return (
                FileRangeResponder(
                    reader: reader, fileName: fileName,
                    contentType: container == .mov ? "video/quicktime" : "video/mp4"),
                DeliveryFacts(served: probe), probe.chapterList.chapters(from: 0), probe.videoAspectRatio,
                reader.linkSample)
        }
    }

    /// Idempotent. The reader is released by its owner, after this returns.
    ///
    /// A bridged delivery then writes what it cost, once its segment reads have returned. A read
    /// parked in a stuck source read is left to the reader's release after 2 s.
    public func stop() async {
        directPreview?.stop()
        await server.stop()
        bridge?.subtitleLines.finish()
        bridge?.emptyStretches.finish()
        guard let bridge, bridge.reads.stop() else { return }
        _ = await Self.race(against: .seconds(2), on: clock) { await bridge.reads.allReturned() }
        let report = bridge.report(of: await server.records)
        BridgeReport.log.notice("\(report)")
    }

    /// Races `work` against `deadline`, abandoning the work if the deadline wins. Nil on
    /// timeout. A deadline that passes with `listing` further on than when it started starts
    /// again.
    ///
    /// Unstructured on purpose: a task group would await the child even after `cancelAll()`,
    /// so a wedged source stalls the caller until the source's own socket timeout. Abandoned
    /// work ends when its read returns and holds only memory.
    private static func race<Value: Sendable>(
        against deadline: Duration, on clock: any Clock<Duration>, restartedBy listing: ListingProgress? = nil,
        _ work: @escaping @Sendable () async throws -> Value
    ) async -> Result<Value, any Error>? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result<Value, any Error>?, Never>) in
            let latch = OneShotLatch(continuation)
            let working = Task { () -> Result<Value, any Error> in
                do { return .success(try await work()) } catch { return .failure(error) }
            }
            let timer = Task {
                var seen = listing?.packetsRead
                while (try? await clock.sleep(for: deadline)) != nil {
                    let read = listing?.packetsRead
                    guard let read, read != seen else {
                        working.cancel()          // cooperative only: a wedged read ignores it
                        latch.resume(nil)
                        return
                    }
                    seen = read
                }
            }
            Task {
                let result = await working.value
                timer.cancel()
                latch.resume(result)
            }
        }
    }
}

/// Resumes a `CheckedContinuation` exactly once. The work and the deadline can each try to
/// complete it, and a double resume traps.
private final class OneShotLatch<Value: Sendable>: Sendable {
    private let box: Mutex<CheckedContinuation<Value?, Never>?>

    init(_ continuation: CheckedContinuation<Value?, Never>) {
        box = Mutex(continuation)
    }

    func resume(_ value: Value?) {
        let continuation = box.withLock { stored -> CheckedContinuation<Value?, Never>? in
            defer { stored = nil }
            return stored
        }
        continuation?.resume(returning: value)
    }
}
