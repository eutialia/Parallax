import Foundation
import ParallaxCore

extension DiagnosticsLog {
    /// The reads run detached: `sessions()` opens and scans every retained run for the crash marker,
    /// one run's log can be half a megabyte, and the export re-reads and concatenates all of them —
    /// up to a few megabytes of file reads that would otherwise run on the main actor while the
    /// screen pushes, the same class of main-thread stall this feature exists to investigate.
    nonisolated func readSessions() async -> [DiagnosticsSession] {
        await Task.detached(priority: .userInitiated) { self.sessions() }.value
    }

    nonisolated func readText(of session: DiagnosticsSession) async -> String {
        await Task.detached(priority: .userInitiated) { self.text(of: session) }.value
    }

    /// Every retained run written as one file under the log's export directory.
    nonisolated func writeExport() async throws -> URL {
        try await Task.detached(priority: .userInitiated) { try self.exportReport() }.value
    }

    /// Every retained run as one file, read into memory.
    nonisolated func exportFile() async throws -> DiagnosticsExportFile {
        try await Task.detached(priority: .userInitiated) {
            let url = try self.exportReport()
            return DiagnosticsExportFile(fileName: url.lastPathComponent, payload: try Data(contentsOf: url))
        }.value
    }
}

public nonisolated struct DiagnosticsExportFile: Sendable {
    public let fileName: String
    public let payload: Data

    public init(fileName: String, payload: Data) {
        self.fileName = fileName
        self.payload = payload
    }
}

/// The handoff server as the screen drives it.
public nonisolated protocol DiagnosticsHandoffServing: Sendable {
    func start() async throws -> DiagnosticsHandoffServer.Endpoint
    func waitUntilStopped() async
    func stop() async
}

extension DiagnosticsHandoffServer: DiagnosticsHandoffServing {}
