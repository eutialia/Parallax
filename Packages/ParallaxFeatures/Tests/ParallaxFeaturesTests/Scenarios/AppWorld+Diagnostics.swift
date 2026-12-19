import Foundation
import ParallaxFeatures
import Testing

extension AppWorld {
    /// This run's log, as its page under Settings → Diagnostics shows it.
    func thisRunsLog(sourceLocation: SourceLocation = #_sourceLocation) async throws -> String {
        let diagnostics = app.makeDiagnostics()
        await diagnostics.reload()
        guard case .runs(let rows, _) = diagnostics.savedRuns else {
            throw StateNeverArrived(awaitedAt: sourceLocation)
        }
        let row = try #require(rows.first { $0.subtitle.hasPrefix("This run · ") }, sourceLocation: sourceLocation)
        let page = app.makeDiagnosticsSession(row.session)
        await page.load()
        guard case .loaded(let text) = page.log else { throw StateNeverArrived(awaitedAt: sourceLocation) }
        return text
    }

    /// The messages this run's log holds under `category`, in order, without their stamp, level and
    /// thread.
    func thisRunsRecords(_ category: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> [String] {
        try await thisRunsLog(sourceLocation: sourceLocation)
            .split(separator: "\n")
            .compactMap { line in
                line.range(of: "[\(category)] ").map { line[$0.upperBound...].drop { $0 != " " }.dropFirst() }
            }
            .map(String.init)
    }
}
