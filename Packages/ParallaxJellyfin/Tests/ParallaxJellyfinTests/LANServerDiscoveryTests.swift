import Foundation
import ParallaxCoreTestSupport
import Synchronization
import Testing
import ParallaxJellyfin

/// Discovery driven through the broadcaster and clock it is handed, the same two edges the app's
/// environment fills: no sockets, no wall-clock waits.
@Suite("LANServerDiscovery", .timeLimit(.minutes(1)))
@MainActor
struct LANServerDiscoveryTests {
    nonisolated private static func payload(address: String = "http://192.168.1.10:8096", id: String = "abc", name: String = "Den") -> Data {
        Data(#"{"Address":"\#(address)","Id":"\#(id)","Name":"\#(name)"}"#.utf8)
    }

    private let payload = Self.payload()

    private func discovery(
        _ batches: [[Data]], clock: TestClock = TestClock()
    ) -> (LANServerDiscovery, ScriptedBroadcaster) {
        let scripted = ScriptedBroadcaster(batches)
        return (LANServerDiscovery(clock: clock, broadcaster: { scripted($0) }), scripted)
    }

    private func untilFinished(_ discovery: LANServerDiscovery) async {
        await untilSettled { await discovery.isDiscovering == false }
    }

    /// Lets `count` of the two-second waits between passes run out, each once it has started.
    private func waitsBetweenPasses(_ count: Int, on clock: TestClock) async throws {
        for _ in 0..<count {
            try await clock.waitForSleep(dueIn: .seconds(2))
            clock.advance(by: .seconds(2))
        }
    }

    @Test("A Jellyfin answer on the port is listed by its id, name and address")
    func listsAWellFormedAnswer() async {
        let (discovery, _) = discovery([[Self.payload(id: "abc123", name: "Living Room")]])

        discovery.start()
        await untilFinished(discovery)

        #expect(discovery.discovered == [
            DiscoveredServer(id: "abc123", name: "Living Room", address: URL(string: "http://192.168.1.10:8096")!),
        ])
    }

    /// Anything on a broadcast port can answer, so every malformed shape has to be rejected rather
    /// than surfaced as a server entry the user can't actually connect to.
    @Test(
        "Unusable answers are not listed",
        arguments: [
            (Data([0xFF, 0xFE, 0x00, 0x01]), "not JSON at all"),
            (Data(#"{"Address":"http://192.168.1.10:8096","Id":"abc123"}"#.utf8), "missing the required Name"),
            (Data(#"{"Id":"abc","Name":"x"}"#.utf8), "missing the required Address"),
            (Data(#"{"Address":"http://192.168.1.10:8096","Name":"x"}"#.utf8), "missing the required Id"),
            (Self.payload(address: "not a url at all"), "an Address with no host"),
            (Data("".utf8), "an empty payload"),
        ] as [(Data, String)]
    )
    func rejectsUnusableAnswers(answer: Data, reason: String) async {
        let (discovery, _) = discovery([[answer]])

        discovery.start()
        await untilFinished(discovery)

        #expect(discovery.discovered.isEmpty, "\(reason) must be rejected")
    }

    /// The reason retries exist: iOS keeps the app active through the Local Network permission
    /// alert and exposes no authorization status, so the only way to notice a late grant is to
    /// broadcast again. Passes stop the moment something answers.
    @Test("Discovery re-broadcasts across empty passes, stops on the first hit, and dedupes")
    func retriesUntilServerFound() async throws {
        let clock = TestClock()
        let (discovery, scripted) = discovery([[], [], [payload], [payload]], clock: clock)

        discovery.start(retries: 5)
        try await waitsBetweenPasses(2, on: clock)
        await untilFinished(discovery)

        #expect(discovery.discovered.map(\.id) == ["abc"])
        #expect(scripted.calls == 3, "passes 4 and 5 must never run once a server answered")
    }

    @Test("The wait between passes runs on the injected clock, and the next pass follows its expiry")
    func retryWaitsOnTheClock() async throws {
        let clock = TestClock()
        let (discovery, scripted) = discovery([[], [payload]], clock: clock)

        discovery.start(retries: 1)
        try await clock.waitForSleep(dueIn: .seconds(2))
        #expect(scripted.calls == 1)
        #expect(discovery.discovered.isEmpty)

        clock.advance(by: .seconds(2))
        await untilFinished(discovery)

        #expect(scripted.calls == 2)
        #expect(discovery.discovered.map(\.id) == ["abc"])
    }

    /// Retries are bounded: a network with no Jellyfin must not broadcast forever.
    @Test("With no server found, exactly retries + 1 passes run")
    func exhaustsRetries() async throws {
        let clock = TestClock()
        let (discovery, scripted) = discovery([], clock: clock)

        discovery.start(retries: 2)
        try await waitsBetweenPasses(2, on: clock)
        await untilFinished(discovery)

        #expect(scripted.calls == 3)
        #expect(discovery.discovered.isEmpty)
    }

    /// One pass can carry several answers, and a repeated id within it is the same server.
    @Test("Duplicate ids within a pass collapse while distinct servers all survive, in arrival order")
    func dedupesWithinAPass() async {
        let second = Self.payload(address: "http://192.168.1.11:8096", id: "def", name: "Attic")
        let (discovery, _) = discovery([[payload, second, payload]])

        discovery.start()
        await untilFinished(discovery)

        #expect(discovery.discovered.map(\.id) == ["abc", "def"])
    }

    /// Unparseable answers must not stop the pass or count as a find.
    @Test("Garbage on the port doesn't count as a discovered server")
    func garbageDoesNotCountAsAFind() async throws {
        let clock = TestClock()
        let (discovery, scripted) = discovery([[Data([0x00, 0x01])], [payload]], clock: clock)

        discovery.start(retries: 1)
        try await waitsBetweenPasses(1, on: clock)
        await untilFinished(discovery)

        #expect(scripted.calls == 2, "an unusable answer is not a find, so the retry still runs")
        #expect(discovery.discovered.map(\.id) == ["abc"])
    }

    /// A second `start()` while a run is in flight must be a no-op — the launch screen and the
    /// add-server sheet can both ask, and a doubled broadcast would double the passes.
    @Test("start() is idempotent while a run is in flight")
    func startIsIdempotent() async {
        let (discovery, scripted) = discovery([[payload]])

        discovery.start()
        discovery.start()
        await untilFinished(discovery)

        #expect(scripted.calls == 1)
    }

    /// A finished run leaves the object reusable, and a fresh run is ADDITIVE — a server found
    /// earlier must not disappear from the list because the second pass didn't see it, and one it
    /// sees again is the same server, not a second row.
    @Test("A run after one finishes is additive and dedupes against earlier runs")
    func laterRunIsAdditive() async {
        let second = Self.payload(address: "http://192.168.1.11:8096", id: "def", name: "Attic")
        let (discovery, _) = discovery([[payload], [payload, second]])

        discovery.start()
        await untilFinished(discovery)
        discovery.start()
        await untilFinished(discovery)

        #expect(discovery.discovered.map(\.id) == ["abc", "def"])
    }

    @Test("A server that answers from a new address keeps its place in the list with that address")
    func movedServerTakesItsNewAddress() async {
        let attic = Self.payload(address: "http://192.168.1.11:8096", id: "def", name: "Attic")
        let moved = Self.payload(address: "http://192.168.1.20:8096")
        let (discovery, _) = discovery([[payload, attic], [moved]])
        discovery.start()
        await untilFinished(discovery)

        discovery.start()
        await untilFinished(discovery)

        #expect(discovery.discovered.map(\.address.absoluteString) == ["http://192.168.1.20:8096", "http://192.168.1.11:8096"])
    }

    @Test("stop() ends the run's wait and lets a later run start")
    func stopEndsTheRun() async throws {
        let clock = TestClock()
        let (discovery, scripted) = discovery([], clock: clock)
        discovery.start(retries: 1)
        try await clock.waitForSleep(dueIn: .seconds(2))

        discovery.stop()

        #expect(discovery.isDiscovering == false)
        #expect(clock.pendingSleeps.isEmpty)
        discovery.start()
        await untilSettled { scripted.calls == 2 }
    }

    // Changed: a stopped run's answers no longer land; it may have ended because the screen closed.
    @Test("A stopped run finishing late lists nothing it heard, and leaves the run that replaced it discovering")
    func staleRunFinishLeavesNewRun() async throws {
        let clock = TestClock()
        let held = HeldBroadcaster(firstAnswer: payload)
        let discovery = LANServerDiscovery(clock: clock, broadcaster: { held($0) })
        defer { held.release() }
        discovery.start()
        await untilSettled { held.isHolding }

        discovery.stop()
        discovery.start(retries: 2)
        try await clock.waitForSleep(dueIn: .seconds(2))
        held.release()
        // A whole pass of the new run, so the old one has had time to finish.
        clock.advance(by: .seconds(2))
        try await clock.waitForSleep(dueIn: .seconds(2))

        #expect(discovery.discovered.isEmpty)
        #expect(discovery.isDiscovering)
    }
}

/// Hands back the scripted answer batches in order (then empties), counting passes.
private final class ScriptedBroadcaster: Sendable {
    private let state: Mutex<(batches: [[Data]], calls: Int)>

    init(_ batches: [[Data]]) { state = Mutex((batches, 0)) }

    var calls: Int { state.withLock { $0.calls } }

    func callAsFunction(_ timeout: TimeInterval) -> [Data] {
        state.withLock { state in
            state.calls += 1
            return state.batches.isEmpty ? [] : state.batches.removeFirst()
        }
    }
}

/// Blocks its first pass until released, as a real broadcast blocks in `recvfrom`, then answers
/// with `firstAnswer`. Every later pass answers nothing at once.
private final class HeldBroadcaster: Sendable {
    private let firstAnswer: Data
    private let gate = DispatchSemaphore(value: 0)
    private let calls = Mutex(0)
    private let holding = Mutex(false)

    init(firstAnswer: Data) { self.firstAnswer = firstAnswer }

    var isHolding: Bool { holding.withLock { $0 } }

    func release() { gate.signal() }

    func callAsFunction(_ timeout: TimeInterval) -> [Data] {
        let call = calls.withLock { calls in
            defer { calls += 1 }
            return calls
        }
        guard call == 0 else { return [] }
        holding.withLock { $0 = true }
        gate.wait()
        return [firstAnswer]
    }
}
