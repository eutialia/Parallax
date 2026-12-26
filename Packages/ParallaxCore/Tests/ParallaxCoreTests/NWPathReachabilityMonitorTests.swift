import ParallaxCore
import Testing

@Suite("Network reachability", .timeLimit(.minutes(1)))
struct NWPathReachabilityMonitorTests {
    @Test("each reader is told the current state first, also while another reads and after one stopped")
    func everyReaderStartsWithTheCurrentState() async throws {
        let monitor = NWPathReachabilityMonitor()
        var first = monitor.pathUpdates.makeAsyncIterator()
        let current = try #require(await first.next())

        let stopped = Task { for await _ in monitor.pathUpdates {} }
        stopped.cancel()
        await stopped.value

        var second = monitor.pathUpdates.makeAsyncIterator()
        #expect(await second.next()?.isSatisfied == current.isSatisfied)
    }
}
