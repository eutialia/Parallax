// No end reaches: a crash report written after a run's log is full. Only `CrashSentinel`'s signal handler writes past the cap, and no test can crash its own process.
import Foundation
import Testing
@testable import ParallaxCore

@Suite("The retained log's file")
struct DiagnosticsSinkTests {
    /// A crash report is written by a signal handler that cannot consult the cap, and must land even
    /// when ordinary records have already been cut off.
    @Test("uncapped writes still land after the cap has closed")
    func sinkUncappedBypassesTheCap() throws {
        let url = Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let sink = try #require(DiagnosticsSink(url: url))

        let record = String(repeating: "x", count: 1024)
        for _ in 0..<(DiagnosticsSink.recordByteCap / 1024 + 2) {
            sink.append(record)
        }
        // A sentinel that shares no words with the truncation notice — "dropped" appears in the
        // notice itself, so it cannot witness a record having been dropped.
        sink.append("SENTINEL-ORDINARY-RECORD")
        sink.appendUncapped("\(CrashSentinel.crashMarker) signal=SIGSEGV")

        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("SENTINEL-ORDINARY-RECORD") == false)
        #expect(text.contains(CrashSentinel.crashMarker))
    }

    private static func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("diagnostics-\(UUID().uuidString).log")
    }
}
