import Foundation
import Observation
import ParallaxCore

/// Backs Settings → Diagnostics: the saved runs and the retained-logging switch.
@Observable
@MainActor
public final class DiagnosticsModel {
    private var sessions: [DiagnosticsSession] = []
    /// Owned here once read: the switch changes only through `toggleLogging()`, so a reload of the
    /// runs never writes it back.
    public private(set) var isLoggingEnabled: Bool

    private let log: DiagnosticsLog
    private let flush: @Sendable () async -> Void

    init(log: DiagnosticsLog, flushSMBConnections: @escaping @Sendable () async -> Void) {
        self.log = log
        flush = flushSMBConnections
        isLoggingEnabled = log.isEnabled
    }

    /// What the Saved Runs section lists.
    public enum SavedRuns: Equatable {
        /// No run is kept; `note` says why when logging is off.
        case none(note: String?)
        case runs([DiagnosticsRunRow], footer: String)
    }

    public var savedRuns: SavedRuns {
        guard !sessions.isEmpty else { return .none(note: isLoggingEnabled ? nil : "Logging off") }
        return .runs(
            sessions.map(DiagnosticsRunRow.init),
            footer: "Newest first. The last \(log.retainedSessions) runs are kept."
        )
    }

    /// The logging switch's value.
    public var loggingValue: String { isLoggingEnabled ? "On" : "Off" }

    /// What the screen's `.task` runs.
    public func reload() async {
        sessions = await log.readSessions()
    }

    public func toggleLogging() {
        isLoggingEnabled.toggle()
        log.isEnabled = isLoggingEnabled
    }

    public func deleteLogs() async {
        log.clear()
        await reload()
    }

    /// The report Share Logs hands over, read when the share is performed so it ends at the latest line.
    public func export() async throws -> DiagnosticsExportFile {
        try await log.exportFile()
    }

    /// Runs the foreground SMB flush on demand, so the disconnects a post-resume watchdog kill hangs
    /// on can be reproduced without backgrounding the app over an open folder.
    public func flushSMBConnections() async {
        await flush()
    }
}

/// One saved run as the Saved Runs list names it.
public nonisolated struct DiagnosticsRunRow: Identifiable, Equatable, Sendable {
    public let session: DiagnosticsSession
    /// When the run started, and whether it is this one.
    public let title: String
    /// The log's size, after "Crashed" when the run ended in a crash.
    public let subtitle: String
    public var id: String { session.id }
    public var endedInCrash: Bool { session.endedInCrash }

    public init(_ session: DiagnosticsSession) {
        self.session = session
        title = Self.title(for: session)
        let size = Int64(session.byteCount).formatted(.byteCount(style: .file))
        subtitle = session.endedInCrash ? "Crashed · \(size)" : size
    }

    static func title(for session: DiagnosticsSession) -> String {
        let when = session.startedAt.formatted(date: .abbreviated, time: .shortened)
        return session.isCurrent ? "\(when) (this run)" : when
    }
}

/// Backs one saved run's page: its crash line, when it ended in one, and its log.
@Observable
@MainActor
public final class DiagnosticsSessionModel {
    public let title: String
    /// The crash section shows exactly when there is one.
    public let crashSummary: String?
    public enum Log: Equatable {
        case loading
        case loaded(String)
    }

    public private(set) var log = Log.loading

    private let session: DiagnosticsSession
    private let diagnosticsLog: DiagnosticsLog

    init(session: DiagnosticsSession, log: DiagnosticsLog) {
        self.session = session
        diagnosticsLog = log
        title = DiagnosticsRunRow.title(for: session)
        crashSummary = session.crashSummary
    }

    /// What the page's `.task` runs.
    public func load() async {
        log = .loaded(await diagnosticsLog.readText(of: session))
    }
}
