import Foundation

/// Coalesces a burst of `update(_:)` calls into a single emission on `stream`, delivered
/// `delay` after the last update. Each new value cancels the pending one — for-await over
/// `stream` to receive only the settled value (e.g. a search field that fires once typing stops).
public actor AsyncDebouncer<Value: Sendable> {
    /// The debounced output; for-await over it to receive settled values.
    public nonisolated let stream: AsyncStream<Value>
    private nonisolated let continuation: AsyncStream<Value>.Continuation
    private let delay: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private var currentTask: Task<Void, Never>?

    /// - Parameter sleep: how the pending emission waits out the delay, on the owner's clock.
    public init(delay: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.delay = delay
        self.sleep = sleep
        (self.stream, self.continuation) = AsyncStream<Value>.makeStream()
    }

    public func update(_ value: Value) {
        currentTask?.cancel()
        let continuation = self.continuation
        let delay = self.delay
        let sleep = self.sleep
        currentTask = Task {
            // Checked after the sleep rather than by its throw: a sleep that finished can still be
            // waiting for the actor when the next update cancels it.
            try? await sleep(delay)
            guard !Task.isCancelled else { return }
            continuation.yield(value)
        }
    }

    deinit {
        // Stream consumers iterating `.stream` exit cleanly on owner release.
        // The unstructured Task captures `continuation` by value, not `self`,
        // so its pending yield (if any) becomes a no-op once the stream finishes.
        continuation.finish()
    }
}
