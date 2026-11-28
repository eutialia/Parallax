import ParallaxTestPolling
import Testing

/// Polls `condition` until it holds — and FAILS if it never does.
///
/// For work that finishes on a thread or an unstructured `Task` the test has nothing to await on.
/// The condition is `async` so a test can poll actor state as easily as a fake's plain ledgers.
///
/// Scheduler turns first, then a `Ceiling`-bounded tail for anything a `Task.yield` alone does not
/// drive.
///
/// Exhaustion records an Issue at the CALL SITE (`#_sourceLocation`) rather than returning quietly:
/// a silent give-up left the following `#expect` to report the failure, and where the poll was the
/// whole assertion — "the plot is eventually freed" — nothing reported it at all.
public func untilSettled(
    _ condition: @Sendable () async -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    for _ in 0..<1_000 {
        if await condition() { return }
        await Task.yield()
    }
    guard let settled = try? await Ceiling.poll(.seconds(5), every: .milliseconds(1), until: condition),
          !settled
    else { return }
    Issue.record(
        "the condition never settled within 1,000 scheduler turns and 5 seconds",
        sourceLocation: sourceLocation
    )
}
