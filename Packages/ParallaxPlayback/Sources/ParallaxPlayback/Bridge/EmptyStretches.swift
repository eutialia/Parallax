import Foundation
import Synchronization

/// A stretch of a bridged file's video the file holds no pictures for: its bytes there are
/// zero, as a download that never finished leaves them.
public struct EmptyStretch: Sendable, Equatable {
    /// From the start of playback.
    public let start: Duration
    /// Where playback resumes: in the second picture from the next keyframe that has data.
    /// Nil where none follows.
    public let end: Duration?

    public init(start: Duration, end: Duration?) {
        self.start = start
        self.end = end
    }
}

/// The empty stretches the reads of one bridged file have passed.
final class EmptyStretches: Sendable {
    /// Nanoseconds of the file's own time. `end` is `.max` where no picture follows.
    struct Span: Equatable {
        let start: Int64
        let end: Int64
    }

    private struct State {
        var spans: [Span] = []
        var listeners: [Int: @Sendable ([Span]?) -> Void] = [:]
        var nextListener = 0
        var isFinished = false
    }

    private let state = Mutex(State())

    /// A read passed a stretch with no pictures from `start` to `end`, or to the end of the
    /// file. Two reads of one stretch start at different pictures of it.
    func take(from start: Int64, to end: Int64?) {
        state.withLock { state in
            let merged = Self.merged(state.spans, with: Span(start: start, end: end ?? .max))
            guard !state.isFinished, merged != state.spans else { return }
            state.spans = merged
            state.listeners.values.forEach { $0(merged) }
        }
    }

    /// Whether a stretch already taken holds `time`.
    func holds(_ time: Int64) -> Bool {
        state.withLock { $0.spans.contains { $0.start <= time && time < $0.end } }
    }

    /// `spans`, in time order with none touching another, with `span` added to them.
    static func merged(_ spans: [Span], with span: Span) -> [Span] {
        guard span.start < span.end else { return spans }
        let apart = spans.filter { $0.end < span.start || $0.start > span.end }
        let joined = spans.filter { !($0.end < span.start || $0.start > span.end) } + [span]
        let one = Span(start: joined.map(\.start).min()!, end: joined.map(\.end).max()!)
        return (apart + [one]).sorted { $0.start < $1.start }
    }

    /// Every stretch passed so far, in time order, then all of them again each time a read
    /// passes one more. `zero` is the time in the file that item time zero falls on. Ends when
    /// the delivery stops.
    func stretches(from zero: Int64) -> AsyncStream<[EmptyStretch]> {
        AsyncStream { continuation in
            let listener: @Sendable ([Span]?) -> Void = { spans in
                guard let spans else { return continuation.finish() }
                continuation.yield(spans.map {
                    EmptyStretch(
                        start: .nanoseconds(max($0.start - zero, 0)),
                        end: $0.end == .max ? nil : .nanoseconds($0.end - zero))
                })
            }
            let id = state.withLock { state -> Int? in
                listener(state.spans)
                guard !state.isFinished else { return nil }
                state.nextListener += 1
                state.listeners[state.nextListener] = listener
                return state.nextListener
            }
            guard let id else { return continuation.finish() }
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { _ = $0.listeners.removeValue(forKey: id) }
            }
        }
    }

    func finish() {
        let listeners = state.withLock { state in
            defer { state.listeners = [:] }
            state.isFinished = true
            return Array(state.listeners.values)
        }
        listeners.forEach { $0(nil) }
    }
}
