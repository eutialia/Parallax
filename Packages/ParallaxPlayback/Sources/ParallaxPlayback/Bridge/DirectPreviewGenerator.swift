import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Synchronization

/// Lazily extracts single scrub-preview keyframes from a direct-play MP4 or MOV served through
/// `LocalMediaServer`. Reuses one `AVAssetImageGenerator` (keeping the parsed `moov` warm across
/// scrubs), applies track rotation, and cancels pending grabs when the delivery stops.
final class DirectPreviewGenerator: Sendable {
    /// Wraps `AVAssetImageGenerator` (not yet annotated `Sendable` in AVFoundation). Only the
    /// generator's thread-safe asynchronous generation and cancellation methods are called after
    /// configuration completes under `state`'s lock.
    private struct Box: @unchecked Sendable {
        let generator: AVAssetImageGenerator
    }

    private struct State {
        var box: Box?
        var isStopped = false
    }

    private let url: URL
    private let state = Mutex(State())

    /// Bucket width for cache deduplication on direct-play files (where the sample table's exact
    /// keyframe list is not held in memory).
    static let bucketSeconds: Double = 2.0

    init(url: URL) {
        self.url = url
    }

    static func bucket(for time: Duration) -> Int64 {
        let seconds = max(0, Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18)
        return Int64((seconds / bucketSeconds).rounded(.down))
    }

    func frame(at time: Duration) async -> CGImage? {
        guard !Task.isCancelled, let box = activeBox() else { return nil }
        let seconds = max(0, Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18)
        let target = CMTime(seconds: seconds, preferredTimescale: 600)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.generator.generateCGImageAsynchronously(for: target) { image, _, _ in
                    continuation.resume(returning: image)
                }
            }
        } onCancel: {
            box.generator.cancelAllCGImageGeneration()
        }
    }

    func stop() {
        let box = state.withLock { state -> Box? in
            state.isStopped = true
            let existing = state.box
            state.box = nil
            return existing
        }
        box?.generator.cancelAllCGImageGeneration()
    }

    private func activeBox() -> Box? {
        state.withLock { state in
            guard !state.isStopped else { return nil }
            if let box = state.box { return box }
            let asset = AVURLAsset(url: url)
            let made = AVAssetImageGenerator(asset: asset)
            made.appliesPreferredTrackTransform = true
            made.maximumSize = CGSize(width: 640, height: 320)
            // Snap to the latest keyframe at or before the target so AVFoundation decodes a single
            // sync frame instead of a full GOP, matching bridged-file keyframe semantics.
            made.requestedTimeToleranceBefore = CMTime(seconds: 10, preferredTimescale: 600)
            made.requestedTimeToleranceAfter = .zero
            let box = Box(generator: made)
            state.box = box
            return box
        }
    }
}
