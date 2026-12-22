import CoreGraphics
import Observation

/// The player's side of the subtitle overlay: the loaded source, the engine clock and the clock
/// the driver ticks on.
@MainActor
public struct SubtitleFeed {
    /// The loaded source and its generation, or nil when the overlay has nothing to draw.
    /// Generation, not identity: a freed renderer's address can be reused by the next one.
    let source: () -> (source: SubtitleRenderer, generation: Int)?
    /// The engine's playhead in seconds, or nil while it can't be read (no engine, or an
    /// invalid clock time).
    let engineSeconds: () -> Double?
    let clock: any Clock<Duration>

    public init(
        source: @escaping () -> (source: SubtitleRenderer, generation: Int)?,
        engineSeconds: @escaping () -> Double?,
        clock: any Clock<Duration>
    ) {
        self.source = source
        self.engineSeconds = engineSeconds
        self.clock = clock
    }
}

/// Polls the engine clock ~15×/s and keeps the frame the track says belongs on screen now.
/// Playback-state beats (0.5s) are far too coarse for sub-second cues, so it reads the engine
/// clock directly. Owned by one overlay mount; the overlay draws `shownFrame`.
@Observable
@MainActor
public final class SubtitleDriver {
    /// Where the overlay wants the canvas, in points.
    public struct Canvas: Equatable, Sendable {
        public let rect: CGRect
        public let storage: CGSize?

        public init(rect: CGRect, storage: CGSize?) {
            self.rect = rect
            self.storage = storage
        }
    }

    static let tick: Duration = .milliseconds(66)

    private(set) var frame: SubtitleFrame?
    /// While the engine clock can't be read the last frame is hidden, not discarded: the
    /// renderer's change-tracking doesn't know the overlay blanked, so discarding would lose the
    /// cue until the next cue transition once the clock returns.
    private(set) var clockValid = true
    /// Bumped on every `run` start and `clear()` so a cancelled loop resuming from an in-flight
    /// `await source.frame(at:)` can never overwrite a subsequent `clear()` with a stale bitmap.
    private var runToken: UInt64 = 0

    public init() {}

    public var shownFrame: SubtitleFrame? { clockValid ? frame : nil }

    /// Blanks the current frame without starting a polling loop — used when no client subtitle
    /// renderer is installed so `SubtitleOverlayView` stays completely idle.
    public func clear() {
        runToken &+= 1
        if frame != nil { frame = nil }
    }

    /// Runs until cancelled. The canvas is pushed when the source's generation, the rect or the
    /// scale changes, and `onCanvasPushed` runs after each push. `frame(at:)` is skipped when the
    /// engine timestamp (rounded to milliseconds) and the renderer's configuration version haven't
    /// moved since the last render, avoiding actor hops and libass locks while paused.
    public func run(_ feed: SubtitleFeed, scale: CGFloat, canvas: () -> Canvas,
                    onCanvasPushed: () -> Void) async {
        runToken &+= 1
        let token = runToken
        var pushed: CanvasKey?
        var lastSample: RenderSample?
        while !Task.isCancelled, token == runToken {
            guard let (source, generation) = feed.source() else {
                // Unguarded, this write would notify the overlay on every tick of a session
                // with subtitles off: `SubtitleFrame` is not Equatable.
                if frame != nil { frame = nil }
                pushed = nil
                lastSample = nil
                try? await feed.clock.sleep(for: Self.tick)
                continue
            }
            let wanted = canvas()
            let key = CanvasKey(generation: generation, rect: wanted.rect, scale: scale)
            if key != pushed, wanted.rect.size != .zero {
                await source.setCanvas(size: wanted.rect.size, scale: scale, storageSize: wanted.storage)
                guard !Task.isCancelled, token == runToken else { return }
                pushed = key
                lastSample = nil
                onCanvasPushed()
            }
            // AVKit always reports a valid time (0 at the start), so a genuine 0:00 cue shows.
            // Matching absolute cue times against the engine clock holds only while an
            // out-of-buffer transcode seek restarts ffmpeg frame-accurately under the item's
            // timeline mapping (see PlayerViewModel.seek(to:)).
            if let now = feed.engineSeconds() {
                if !clockValid { clockValid = true }
                if pushed != nil, let ms = Int64(exactly: (now * 1000).rounded()) {
                    let sample = RenderSample(
                        stateVersion: source.renderStateVersion,
                        millisecond: ms
                    )
                    if sample != lastSample {
                        let fresh = await source.frame(at: now)
                        guard !Task.isCancelled, token == runToken else { return }
                        if let fresh {
                            frame = fresh
                        }
                        lastSample = sample
                    }
                }
            } else {
                if clockValid { clockValid = false }
            }
            try? await feed.clock.sleep(for: Self.tick)
        }
    }

    private struct CanvasKey: Equatable {
        let generation: Int
        let rect: CGRect
        let scale: CGFloat
    }

    private struct RenderSample: Equatable {
        let stateVersion: UInt64
        let millisecond: Int64
    }
}
