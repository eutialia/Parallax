import Foundation
import CoreMedia
import Observation
import Testing
import Synchronization
import ParallaxPlayback

// MARK: — FakePlaybackEngine

/// Deterministic `PlaybackEngine` test double.
///
/// - Push states via `push(_:)` — emitted to the `state` stream in order.
/// - `await settle()` after pushing to wait for the consumer to finish processing
///   every pushed state — the deterministic replacement for a `Task.sleep` barrier.
/// - Inspect recorded calls via `calls`, `loadedAssets`, `selectedAudioTrackID`, etc.
/// - `teardown()` finishes the stream so async `for await` loops terminate.
/// - Call `finish()` to close the stream without recording "teardown".
///
/// On the main actor, as `AVKitEngine` is: commands sent from separate tasks run in the order
/// they were sent. Off it, a teardown can overtake the pause sent before it.
@MainActor
@Observable
public final class FakePlaybackEngine: PlaybackEngine {

    @ObservationIgnored public nonisolated let state: AsyncStream<PlaybackBeat>

    public nonisolated var currentTime: CMTime { .zero }

    /// The session `load()` last opened, stamped onto every `push`. Mirrors the real engine:
    /// a fake is reloadable in place too, and a test that reloads it gets the same boundary the
    /// app relies on.
    @ObservationIgnored public private(set) var session: PlaybackSessionID = .none

    private struct RecordedState {
        var loadedAssets: [PlayableAsset] = []
        var calls: [String] = []
        var selectedAudioTrackID: TrackID? = nil
        var selectedSubtitleTrackID: TrackID? = nil
        var isPlayingNow = false
        var rate: Float = 1
        var hasLoaded = false
        var isTornDown = false
        /// The duration the current session's last duration-carrying beat reported.
        var duration: CMTime?
        var debugInfo = PlaybackDebugInfo.empty
    }
    private var recordedState = RecordedState()

    public var loadedAssets: [PlayableAsset] { recordedState.loadedAssets }
    public var calls: [String] { recordedState.calls }
    public var selectedAudioTrackID: TrackID? { recordedState.selectedAudioTrackID }
    public var selectedSubtitleTrackID: TrackID? { recordedState.selectedSubtitleTrackID }
    /// The engine's transport as STATE, not as the tail of `calls`. `calls` answers "which
    /// commands were issued, in which order"; this answers "where did the transport end up",
    /// which is the invariant a caller that commands the engine from several places actually
    /// owes (`engine.isPlayingNow == vm.desiredPlaying` at quiescence). A test that asserts on
    /// the last logged string instead is order-sensitive to whichever unstructured task happened
    /// to finish last.
    public var isPlayingNow: Bool { recordedState.isPlayingNow }
    /// The rate `setRate` last set, 1 until then.
    public var rate: Float { recordedState.rate }

    /// Lands every seek at once, as a fast engine does. Off by default, which is a slow engine the
    /// contract also allows: suites that script a seek's settle beat by beat need it silent.
    @ObservationIgnored public var landsSeeks = false

    private let continuation: AsyncStream<PlaybackBeat>.Continuation
    /// The hand-off ledger `settle()` reads — see `DrainBarrier`.
    private let barrier: DrainBarrier
    /// One `ParkingGate` per parkable call. See `ParkedCall` and `hold(_:)`.
    private let gates: [ParkedCall: ParkingGate]

    public init() {
        // Two-layer stream. The inner buffered stream keeps the ORIGINAL semantics
        // (`push` never blocks, states queue in order, `finish()` still drains what's
        // already queued, a cancelled consumer ends its loop). The outer `unfolding`
        // stream wraps it purely to expose the one thing a continuation-backed stream
        // can't: the moment the consumer asks for the NEXT element — which is exactly
        // the moment its `for await` body finished processing the previous one.
        let (buffered, cont) = AsyncStream<PlaybackBeat>.makeStream()
        let barrier = DrainBarrier()
        let source = BufferedSource(buffered)
        let gates = Dictionary(uniqueKeysWithValues: ParkedCall.allCases.map { ($0, ParkingGate()) })
        let beatGate = gates[.beat]!
        self.gates = gates
        self.continuation = cont
        self.barrier = barrier
        // Both real engines open their stream with an `.idle` from no session.
        _ = barrier.notePush()
        cont.yield(PlaybackBeat(session: .none, state: .idle))
        self.state = AsyncStream(unfolding: {
            // Re-entered ⇒ the consumer's loop body for every delivered state returned.
            barrier.noteConsumerTurn()
            guard let next = await source.next() else { return nil }
            // The gate sits BETWEEN the pull and the delivery on purpose: that is the
            // window a real beat spends mid-hop to the MainActor, which is the only place
            // a replaced engine's state can still reach a consumer. See `ParkedCall.beat`.
            await beatGate.park()
            barrier.noteDelivery()
            return next
        })
    }

    /// Push a state into the stream immediately, stamped with the current session.
    public func push(_ state: PlaybackState) {
        push(state, from: session)
    }

    /// Push a state stamped with an ARBITRARY session — the superseded-media beat a real engine
    /// drops at its own yield funnel, delivered here so the app side can be held to the same
    /// rule. A fake cannot reproduce the engine-internal race, so the stamp is handed over
    /// directly instead of being raced for.
    public func push(_ state: PlaybackState, from session: PlaybackSessionID) {
        // A push after the stream finished is dropped by the stream, so it must not be
        // counted either — otherwise it would be a debt `settle()` could never clear.
        guard barrier.notePush() else { return }
        if session == self.session, let duration = state.reportedDuration {
            recordedState.duration = duration
        }
        continuation.yield(PlaybackBeat(session: session, state: state))
    }

    /// Finish the stream without recording a "teardown" call.
    public func finish() {
        barrier.noteFinish()
        continuation.finish()
    }

    /// Thrown by `settle()` when the consumer never drained — a real deadlock/bug,
    /// surfaced as a test failure instead of a hung run.
    public struct SettleTimeout: Error, CustomStringConvertible {
        public let pushed: Int
        public let processed: Int
        public var description: String {
            "FakePlaybackEngine.settle() timed out: \(processed) of \(pushed) pushed states processed"
        }
    }

    /// Suspends until every state pushed **so far** has been delivered to the
    /// `state` consumer AND that consumer's `for await` body has run to completion
    /// for each of them.
    ///
    /// Deterministic, not a shorter sleep: an `AsyncStream` iterator only re-enters
    /// the outer stream's producer once the loop body for the previous element has
    /// returned, so "the consumer pulled element n+1" *is* the proof that element n
    /// was fully processed. `settle()` waits for that pull count to reach the push
    /// count — no wall-clock guessing. Note it covers the consumer's own turn only;
    /// work the consumer detaches into a separate `Task` needs its own barrier.
    ///
    /// `timeout` is a safety net for the pathological "nobody will pull again" cases
    /// (nothing subscribed, the consumer parked forever inside its body, or a consumer
    /// that `break`s out of its loop).
    public func settle(timeout: Duration = .seconds(5)) async throws {
        let target = barrier.pushCount()
        guard try await barrier.waitForDrain(upTo: target, timeout: timeout) else {
            throw SettleTimeout(pushed: target, processed: barrier.processedCount())
        }
    }

    /// Opens a new session and publishes `.loading` from it before it suspends, as
    /// `AVKitEngine` does, and throws only what that engine throws: `CancellationError`, for a
    /// load a teardown or another load overtook while it was parked. Media that cannot play
    /// fails on `state`, which is the test's to push.
    @discardableResult
    public func load(_ asset: PlayableAsset) async throws -> PlaybackSessionID {
        recordedState.loadedAssets.append(asset)
        recordedState.calls.append("load")
        recordedState.duration = nil
        let opened = session.next()
        session = opened
        push(.loading, from: opened)
        await gates[.load]!.park()
        guard session == opened, !recordedState.isTornDown else { throw CancellationError() }
        recordedState.hasLoaded = true
        return opened
    }

    public func play() async {
        guard recordedState.hasLoaded else {
            Issue.record("play() before load(): the engine protocol gives it no meaning")
            return
        }
        recordedState.calls.append("play")
        recordedState.isPlayingNow = true
    }

    public func pause() async {
        recordedState.calls.append("pause")
        recordedState.isPlayingNow = false
        await gates[.pause]!.park()
    }

    /// A no-op before `load()`, as the protocol says. With `landsSeeks`, a seek on a loaded stream
    /// publishes an `.observed` beat at `time` once it passes the `.seek` gate.
    public func seek(to time: CMTime) async {
        guard recordedState.hasLoaded else { return }
        let seconds = CMTimeGetSeconds(time)
        let formatted = String(format: "%.1f", seconds)
        recordedState.calls.append("seek(\(formatted))")
        await gates[.seek]!.park()
        let (duration, playing) = (recordedState.duration, recordedState.isPlayingNow)
        guard landsSeeks, let duration else { return }
        push(playing
            ? .playing(position: time, duration: duration, buffered: nil, provenance: .observed)
            : .paused(position: time, duration: duration, buffered: nil, provenance: .observed))
    }

    // MARK: - Gates

    /// A call the fake can park a caller inside, at its suspension point and after it has
    /// recorded itself. Standing in that window is what turns an interleaving into an
    /// observation rather than a race the test has to win. All off by default.
    public enum ParkedCall: CaseIterable, Hashable, Sendable {
        /// Inside `await engine.seek(...)` — the window a synchronous fence can land in
        /// mid-seek.
        case seek
        /// Inside `load(_:)`, after it has opened its session and before it returns: where
        /// `AVKitEngine` waits for the display to switch. A reload has already adopted the new
        /// resolve while the engine has not loaded it.
        case load
        /// State DELIVERY, with the element already pulled from the stream: the beat is in
        /// the consumer's hands but its handler has not run. Cancelling a subscription
        /// cannot recall a state already in flight, so this is what proves the consumer
        /// drops it on identity rather than on luck.
        case beat
        /// Inside `pause()`. The first await of a mid-session reload's prelude, before it has
        /// written a single flag, and the awaited half of an engine swap, so the outgoing
        /// engine is still the live one while a transport command or a beat lands.
        case pause
        /// Inside `teardown()`, before it finishes the stream — a stand-in for a slow,
        /// multi-second teardown, which is what proves a retirement runs off the swap's
        /// critical path.
        case teardown
        /// Inside `setSubtitleTrack(_:)` — the deselect a client-rendered sidecar activation
        /// awaits, and the only seam in the SETTLE half of a reload (the outcome is in, the
        /// intent is not spent yet).
        case subtitleTrack
    }

    /// Park every subsequent `call` until `release(_:)`. No other path is affected.
    public func hold(_ call: ParkedCall) { gates[call]!.hold() }

    /// True while at least one caller is parked on `call`'s gate. `requireEventually`-friendly
    /// proof that the caller really is suspended, so the interleaving under test is not a guess.
    public func hasParked(_ call: ParkedCall) -> Bool { gates[call]!.parkedCount > 0 }

    /// How many callers are parked on `call`'s gate now.
    public func parkedCount(_ call: ParkedCall) -> Int { gates[call]!.parkedCount }

    /// Lift `call`'s gate and resume everything parked on it. Later calls pass straight through.
    public func release(_ call: ParkedCall) { gates[call]!.release() }

    /// Lets the caller parked longest on `call`'s gate through, and keeps the gate held for the
    /// rest: an older seek coming back while a newer one is still inside the engine.
    public func releaseOldest(_ call: ParkedCall) { gates[call]!.releaseOldest() }

    /// Number of states handed to the consumer. Unlike `settle()` this counts DELIVERY, not
    /// processing, so it is the barrier that still works for a subscription the view model
    /// has already cancelled — a cancelled `for await` never comes back for another element,
    /// so its processed count can never advance again.
    public var deliveredBeats: Int { barrier.deliveredCount() }

    /// Records the times, each to a tenth of a second. A scenario pushes the beat itself.
    public func beat(at times: [CMTime]) async {
        let formatted = times.map { String(format: "%.1f", CMTimeGetSeconds($0)) }.joined(separator: ", ")
        recordedState.calls.append("beat(at: [\(formatted)])")
    }

    public func setAudioTrack(_ track: AudioTrack) async {
        recordedState.selectedAudioTrackID = track.id
        recordedState.calls.append("setAudioTrack(\(track.id))")
    }

    public func setSubtitleTrack(_ track: SubtitleTrack?) async {
        recordedState.selectedSubtitleTrackID = track?.id
        recordedState.calls.append(track.map { "setSubtitleTrack(\($0.id))" } ?? "setSubtitleTrack(nil)")
        await gates[.subtitleTrack]!.park()
    }

    public func debugSnapshot() async -> PlaybackDebugInfo { recordedState.debugInfo }

    /// What the engine says of itself from now on, as AVPlayer's logs and item would.
    public func reports(_ info: PlaybackDebugInfo) {
        recordedState.debugInfo = info
    }

    public func setRate(_ rate: Float) async {
        recordedState.rate = rate
    }

    public func teardown() async {
        recordedState.calls.append("teardown")
        recordedState.isTornDown = true
        await gates[.teardown]!.park()
        finish()
    }
}

private extension PlaybackState {
    var reportedDuration: CMTime? {
        switch self {
        case .ready(let duration, _, _), .playing(_, let duration, _, _), .paused(_, let duration, _, _),
             .buffering(_, let duration, _, _):
            duration
        case .idle, .loading, .ended, .failed:
            nil
        }
    }
}

/// One hold-and-release gate — the fake keeps one per `ParkedCall`. `park()` suspends its
/// caller while the gate is up and returns immediately when it isn't, so an unused gate costs
/// nothing and no path branches on which seam it is.
private final class ParkingGate: Sendable {
    private struct State {
        var isHeld = false
        var parked: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    func hold() { state.withLock { $0.isHeld = true } }

    /// The callers suspended here now: `waitUntil`-friendly proof that the interleaving under
    /// test really happened, rather than a guess about scheduling.
    var parkedCount: Int { state.withLock { $0.parked.count } }

    func releaseOldest() {
        let oldest = state.withLock { $0.parked.isEmpty ? nil : $0.parked.removeFirst() }
        oldest?.resume()
    }

    func release() {
        let due = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.isHeld = false
            defer { s.parked = [] }
            return s.parked
        }
        for continuation in due { continuation.resume() }
    }

    func park() async {
        guard state.withLock({ $0.isHeld }) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // Re-read under the lock: `release()` can land between the check above and
            // here, and a continuation appended to a lifted gate would never be resumed.
            let resumeNow = state.withLock { s -> Bool in
                guard s.isHeld else { return true }
                s.parked.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

// MARK: — settle() machinery

/// Holds the inner buffered stream's iterator. `AsyncStream.Iterator` is a
/// non-`Sendable` mutable struct, so it needs a reference home to be pulled from the
/// outer stream's producer closure. Single-consumer by construction (one `for await`
/// over `FakePlaybackEngine.state`), which is what makes the unchecked conformance safe.
private final class BufferedSource: @unchecked Sendable {
    private var iterator: AsyncStream<PlaybackBeat>.Iterator

    init(_ stream: AsyncStream<PlaybackBeat>) {
        self.iterator = stream.makeAsyncIterator()
    }

    /// Nil on finish AND on consumer cancellation — `AsyncStream`'s own iterator
    /// handles both, so the outer stream inherits the original termination behavior.
    func next() async -> PlaybackBeat? {
        await iterator.next()
    }
}

/// The push/deliver/process ledger behind `FakePlaybackEngine.settle()`.
///
/// `processed` advances only when the consumer comes back for another element, so it
/// counts states whose handler RETURNED — never states merely handed over.
private final class DrainBarrier: Sendable {
    /// One `settle()` caller. Registered BEFORE its continuation exists so a
    /// cancellation (or a drain) landing in that window is recorded rather than lost:
    /// `continuation == nil` + `isCancelled` is resolved by whichever side arrives second.
    private struct Waiter {
        let target: Int
        var continuation: CheckedContinuation<Void, Never>?
        var isCancelled = false
    }

    private struct Ledger {
        var pushed = 0
        var delivered = 0
        var processed = 0
        var finished = false
        var nextWaiterID = 0
        var waiters: [Int: Waiter] = [:]
    }

    private let ledger = Mutex(Ledger())

    /// False once the stream is finished — the caller must then drop the push.
    func notePush() -> Bool {
        ledger.withLock { l in
            guard !l.finished else { return false }
            l.pushed += 1
            return true
        }
    }

    func noteFinish() {
        ledger.withLock { $0.finished = true }
    }

    func noteDelivery() {
        ledger.withLock { $0.delivered += 1 }
    }

    /// The consumer pulled again ⇒ everything delivered so far is processed.
    func noteConsumerTurn() {
        let due = ledger.withLock { l -> [CheckedContinuation<Void, Never>] in
            l.processed = l.delivered
            var resumable: [CheckedContinuation<Void, Never>] = []
            for (id, waiter) in l.waiters where waiter.target <= l.processed {
                // Removing an as-yet-continuation-less waiter is the signal its own
                // `withCheckedContinuation` body reads to resume immediately.
                l.waiters.removeValue(forKey: id)
                if let continuation = waiter.continuation { resumable.append(continuation) }
            }
            return resumable
        }
        for continuation in due { continuation.resume() }
    }

    func pushCount() -> Int { ledger.withLock { $0.pushed } }
    func processedCount() -> Int { ledger.withLock { $0.processed } }
    func deliveredCount() -> Int { ledger.withLock { $0.delivered } }

    /// True once `processed >= target`; false if `timeout` elapsed first.
    func waitForDrain(upTo target: Int, timeout: Duration) async throws -> Bool {
        guard ledger.withLock({ $0.processed < target }) else { return true }
        return try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask { await self.park(until: target); return true }
            group.addTask { try await Task.sleep(for: timeout); return false }
            // First child to finish wins; the loser is cancelled (the parked waiter
            // resumes through its cancellation handler, the sleeper just throws).
            let drained = try await group.next() ?? false
            group.cancelAll()
            return drained
        }
    }

    private func park(until target: Int) async {
        let id: Int? = ledger.withLock { l in
            guard l.processed < target else { return nil }
            l.nextWaiterID += 1
            l.waiters[l.nextWaiterID] = Waiter(target: target)
            return l.nextWaiterID
        }
        guard let id else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = ledger.withLock { l -> Bool in
                    // Gone ⇒ the drain already satisfied it. Cancelled ⇒ the handler
                    // below fired before the continuation existed. Either way: resume.
                    guard var waiter = l.waiters[id], !waiter.isCancelled else {
                        l.waiters.removeValue(forKey: id)
                        return true
                    }
                    waiter.continuation = continuation
                    l.waiters[id] = waiter
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            let continuation = ledger.withLock { l -> CheckedContinuation<Void, Never>? in
                guard var waiter = l.waiters[id] else { return nil }
                guard let continuation = waiter.continuation else {
                    waiter.isCancelled = true
                    l.waiters[id] = waiter
                    return nil
                }
                l.waiters.removeValue(forKey: id)
                return continuation
            }
            continuation?.resume()
        }
    }
}
