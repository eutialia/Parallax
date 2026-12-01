import ParallaxCore
import ParallaxCoreTestSupport
import Testing

/// The debouncer as the search field uses it: updates as the user types, on a clock the test moves.
@Suite("AsyncDebouncer", .timeLimit(.minutes(1)))
struct AsyncDebouncerTests {
    private static let delay = Duration.milliseconds(350)

    @Test("a burst of updates delivers only its last value, once the delay has passed after it, and the stream ends with its owner")
    func burstDeliversItsLastValue() async throws {
        let clock = TestClock()
        var debouncer: AsyncDebouncer<String>? = AsyncDebouncer(delay: Self.delay) { try await clock.sleep(for: $0) }
        var values = try #require(debouncer).stream.makeAsyncIterator()

        await debouncer?.update("s")
        try await clock.waitForSleep(dueIn: Self.delay)
        clock.advance(by: .milliseconds(100))
        await debouncer?.update("se")
        try await clock.waitForSleep(dueIn: Self.delay)
        #expect(clock.pendingSleeps == [Self.delay], "a typed character leaves only the newest wait running")
        clock.advance(by: Self.delay)
        #expect(await values.next() == "se")

        await debouncer?.update("sea")
        try await clock.waitForSleep(dueIn: Self.delay)
        clock.advance(by: Self.delay)
        #expect(await values.next() == "sea")

        debouncer = nil
        #expect(await values.next() == nil)
    }
}
