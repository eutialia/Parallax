import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

/// The retained log as ParallaxFeatures drives it: started on a scratch directory, written through a
/// channel, read back as a run.
@Suite("DiagnosticsLog")
struct DiagnosticsLogTests {
    private func withStartedLog(_ body: (DiagnosticsLog, TestClock) throws -> Void) throws {
        let directory = URL.temporaryDirectory.appending(path: "diagnostics-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = TestClock()
        let log = DiagnosticsLog(
            directory: directory, exportDirectory: directory.appending(path: "export"),
            defaults: InMemoryDefaults(), clock: clock, now: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
        log.start()
        try body(log, clock)
    }

    private func thisRun(of log: DiagnosticsLog) throws -> String {
        log.text(of: try #require(log.sessions().first { $0.isCurrent }))
    }

    @Test("A run holds each notice and above in the order written, stamped with the time since it started, and no info")
    func recordsInOrder() throws {
        try withStartedLog { log, clock in
            let channel = log.channel(category: "Probe")
            channel.notice("first")
            channel.info("chatter")
            clock.advance(by: .milliseconds(1_250))
            channel.error("second")

            let records = try thisRun(of: log).split(separator: "\n").filter { $0.contains("[Probe]") }
            #expect(records.map { $0.prefix(24) } == ["[+      0.000] N [Probe]", "[+      1.250] E [Probe]"])
            #expect(records.map { $0.split(separator: " ").last } == ["first", "second"])
        }
    }

    /// A jetsam kill leaves no crash record, so a run that ends on a mark whose headroom had
    /// collapsed is the only way to recognise one afterwards.
    @Test("A mark carries the wall-clock time and the memory headroom")
    func markCarriesWallClockAndHeadroom() throws {
        try withStartedLog { log, _ in
            log.channel(category: "AppLifecycle").mark("scenePhase background → active")

            let record = try #require(try thisRun(of: log).split(separator: "\n").first { $0.contains("[AppLifecycle]") })
            #expect(record.contains(" scenePhase background → active mem="))
            #expect(record.contains(" free / "))
            #expect(record.contains(" used thermal="))
            #expect(record.hasSuffix(" at=2027-01-15T08:00:00Z"))
        }
    }

    /// The cap has to stop the flood WITHOUT going silent about it — a log that just ends looks
    /// identical to a process that died, which is the one thing this file exists to tell apart.
    @Test("A run written past half a megabyte says once where it stopped and keeps nothing after")
    func capAnnouncesItselfOnce() throws {
        try withStartedLog { log, _ in
            let channel = log.channel(category: "Flood")
            let record = String(repeating: "x", count: 1024)
            (0..<600).forEach { _ in channel.notice(record) }
            channel.notice("AFTER-THE-CAP")

            let text = try thisRun(of: log)
            #expect(text.components(separatedBy: "log full at").count - 1 == 1)
            #expect(text.hasSuffix("crash reports still recorded ---\n"))
            #expect(text.contains("AFTER-THE-CAP") == false)
        }
    }
}
