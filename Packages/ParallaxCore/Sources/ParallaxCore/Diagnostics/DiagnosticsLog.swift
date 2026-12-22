import Darwin
import Foundation
import os

/// Severity of one retained diagnostics record. Mirrors the `os.Logger` levels the same call sites
/// use for Console, so a record reads the same in both places.
public enum DiagnosticsLevel: String, Sendable, CaseIterable {
    case debug
    case info
    case notice
    case error
    case fault

    /// Single letter used in the file, so the level never dominates a line's width.
    var symbol: String {
        switch self {
        case .debug: "D"
        case .info: "I"
        case .notice: "N"
        case .error: "E"
        case .fault: "F"
        }
    }

    var osLogType: OSLogType {
        switch self {
        case .debug: .debug
        case .info: .info
        case .notice: .default
        case .error: .error
        case .fault: .fault
        }
    }

    /// Whether a record at this level is written to the retained FILE, as opposed to Console only.
    ///
    /// The file is byte-capped, and its whole value is that the records from just before a crash are
    /// still in it. Anything that fires per scrolled tile — a thumbnail borrow, a cache probe — would
    /// push a wake-time failure out of the file within one flick of the remote. So the cap is
    /// enforced by LEVEL, not by hoping call sites are restrained: `debug` and `info` go to Console
    /// and stop there, and only `notice` and above are retained. A call site that wants something in
    /// the file says `notice`, and that word now means "this must survive the process".
    var isRetained: Bool {
        switch self {
        case .debug, .info: false
        case .notice, .error, .fault: true
        }
    }
}

/// One retained run of the app, as seen from outside the process that wrote it.
public struct DiagnosticsSession: Sendable, Identifiable, Hashable {
    /// The file name, which is also the sort key (it leads with a zero-padded timestamp).
    public let id: String
    public let url: URL
    public let startedAt: Date
    public let byteCount: Int
    /// True for the session this process is writing.
    public let isCurrent: Bool
    /// The crash line `CrashSentinel` wrote, when this session ended in one. The single most
    /// important thing the list can show: which run died, and how.
    public let crashSummary: String?

    public var endedInCrash: Bool { crashSummary != nil }

    /// Public so the diagnostics screen's previews can stand one up. The real ones come from
    /// `DiagnosticsLog.sessions()`.
    public init(
        id: String,
        url: URL,
        startedAt: Date,
        byteCount: Int,
        isCurrent: Bool,
        crashSummary: String?
    ) {
        self.id = id
        self.url = url
        self.startedAt = startedAt
        self.byteCount = byteCount
        self.isCurrent = isCurrent
        self.crashSummary = crashSummary
    }
}

/// Retained on-device logging: a plain text file per app run, kept across launches, readable and
/// exportable from Settings.
///
/// **Why the unified log isn't enough.** `os.Logger` output is the right thing while a debugger or
/// Console is attached, and the wrong thing otherwise. An app can read back only its OWN live
/// process's entries (`OSLogStore(scope: .currentProcessIdentifier)`), so the run that CRASHED is
/// exactly the run whose log is unreachable — and on an Apple TV that went to sleep, no debugger was
/// ever attached to see it live. This writes the records that matter to a file the next launch can
/// still read, with `CrashSentinel` appending a stack when the run ends badly.
///
/// **What belongs in here.** Lifecycle and transition facts — scene phase edges, connection
/// checkout/teardown, the entry and exit of a native call that can hang. NOT per-item chatter: the
/// file is byte-capped, and a scroll's worth of thumbnail records would push the interesting lines
/// out. Anything sensitive is redacted at the CALL SITE, exactly as for Console: this file is meant
/// to be shared with a stranger.
///
/// **Storage.** `directory`, which on device is `Library/Caches/Diagnostics`: the only durable-ish
/// location an app owns on tvOS. The newest `retainedSessions` runs are kept and older ones deleted
/// at startup.
///
/// **One process, one crash handler.** Signal handlers belong to the process, so only the log that
/// `becomeProcessLog()` names arms them, and channels made without a log (`Log.retained`) record
/// into it. Every other instance is a plain file log.
public final class DiagnosticsLog: Sendable {

    /// How many past runs to keep. Enough to hold a crash, the relaunch that followed it, and a
    /// couple of ordinary runs around them, without ever mattering on a cache volume.
    public let retainedSessions = 5

    /// Defaults key for the on/off switch. On by default: the failures this exists for are the ones
    /// nobody thought to turn logging on before.
    private static let enabledDefaultsKey = "diagnostics.retainedLogging.enabled"

    private let directory: URL
    private let exportDirectory: URL
    /// `UserDefaults` is documented thread-safe; the SDK just doesn't mark it Sendable.
    nonisolated(unsafe) private let defaults: UserDefaults
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let state = OSAllocatedUnfairLock(initialState: State())

    struct State {
        /// This run's open file, and when it opened. nil until `start()` opens one.
        var session: Session?
        var isEnabled = true
        var isProcessLog = false
    }

    struct Session {
        let sink: DiagnosticsSink
        let elapsed: @Sendable () -> Duration
    }

    /// - Parameters:
    ///   - directory: where the runs are kept.
    ///   - exportDirectory: where `exportReport()` writes the one file it hands to a share.
    ///   - defaults: holds the on/off switch.
    ///   - clock: stamps each record with the time since the run started. It has to keep running
    ///     while the device sleeps: the gap across a sleep is the evidence that a wake happened.
    ///   - now: wall time, for file names, the session header and the few wall-clock records.
    public init(
        directory: URL,
        exportDirectory: URL,
        defaults: UserDefaults,
        clock: any Clock<Duration>,
        now: @escaping @Sendable () -> Date
    ) {
        self.directory = directory
        self.exportDirectory = exportDirectory
        self.defaults = defaults
        self.clock = clock
        self.now = now
    }

    // MARK: - Lifecycle

    /// Makes this the process's log: the one `CrashSentinel` writes a crash into and the one channels
    /// made without a log record to. Also ignores `SIGPIPE`, which must hold even when logging is
    /// off. The app calls this once, before `start()`.
    public func becomeProcessLog() {
        CrashSentinel.ignoreSIGPIPE()
        state.withLock { $0.isProcessLog = true }
        processLog.withLock { $0 = self }
    }

    /// Opens this run's file, prunes older runs, writes the session header, and, for the process's
    /// log, arms `CrashSentinel`. Call once, as early in launch as possible — records made before
    /// this are dropped.
    ///
    /// Never throws and never traps: a device that can't give us a log file gets an app with no
    /// diagnostics, not an app that fails to start.
    public func start() {
        guard isEnabled else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let url = directory.appendingPathComponent(newSessionFileName())
        guard let sink = openSession(at: url) else { return }
        pruneOldSessions(keeping: url)

        sink.appendUncapped(sessionHeader())
        if state.withLock({ $0.isProcessLog }) {
            CrashSentinel.install(writingTo: sink.descriptor)
        }
    }

    /// Opens `url` as this run's session, or returns nil when a session is already open or the file
    /// can't be opened.
    ///
    /// The file is opened under the lock, after the open-session check: re-enabling logging calls
    /// `start()` again while this run's session is open, and a sink opened before that check would
    /// leak its never-closed descriptor and leave an empty session file behind.
    private func openSession(at url: URL) -> DiagnosticsSink? {
        state.withLock { state in
            guard state.session == nil, let sink = DiagnosticsSink(url: url) else { return nil }
            state.session = Session(sink: sink, elapsed: clock.stopwatch())
            return sink
        }
    }

    /// Whether retained logging is on. Off stops new records AND leaves existing files alone — use
    /// `clear()` to remove them.
    public var isEnabled: Bool {
        get {
            guard defaults.object(forKey: Self.enabledDefaultsKey) != nil else { return true }
            return defaults.bool(forKey: Self.enabledDefaultsKey)
        }
        set {
            defaults.set(newValue, forKey: Self.enabledDefaultsKey)
            state.withLock { $0.isEnabled = newValue }
            // Switching it ON has to open a sink NOW. `start()` runs once at launch and returns
            // early when the flag was off, so without this the toggle reads "On" while every record
            // is still dropped and `CrashSentinel` is still unarmed — and the next crash leaves no
            // file at all. That is precisely the situation somebody turns this on to capture.
            if newValue { start() }
        }
    }

    /// A channel that records into this log, and to Console under `category`.
    public func channel(category: String) -> DiagnosticsChannel {
        DiagnosticsChannel(category: category, log: self)
    }

    // MARK: - Recording

    /// Appends one record, if the level is retained at all (see `DiagnosticsLevel.isRetained`).
    /// Cheap when logging is off, unstarted, or below the retained floor: the message closure is
    /// never evaluated, so a call site can interpolate freely without paying for a disabled log.
    public func record(
        category: String,
        level: DiagnosticsLevel,
        _ message: () -> String
    ) {
        guard level.isRetained else { return }
        let session = state.withLock { $0.isEnabled ? $0.session : nil }
        guard let session else { return }

        session.sink.append("\(Self.timestamp(session.elapsed())) \(level.symbol) [\(category)] \(Self.threadLabel()) \(message())")
    }

    /// States whether the crash handlers are armed and still ours, for the run currently being
    /// written. Call once the third-party native stacks have had a chance to initialise — see
    /// `CrashSentinel.displacedSignals`.
    ///
    /// This exists because the ABSENCE of a crash record is evidence, and evidence is only usable if
    /// the reader can trust that a crash would have been recorded.
    public func recordCrashHandlerState() {
        let displaced = CrashSentinel.displacedSignals()
        let state = displaced.isEmpty ? "all ours" : "DISPLACED: \(displaced.joined(separator: ","))"
        record(category: "CrashSentinel", level: .notice) {
            "handlers armed=\(CrashSentinel.isArmed) \(state)"
        }
    }

    /// Records a record plus the current wall-clock time — for the few edges where "when did this
    /// happen in the real world" is the point (scene phase changes, device wake). The per-record
    /// stamp is elapsed time, which is what orders a log but says nothing about the eight hours the
    /// device spent asleep in between.
    public func recordWithWallClock(
        category: String,
        level: DiagnosticsLevel = .notice,
        _ message: () -> String
    ) {
        let now = Self.iso8601UTC(now())
        record(category: category, level: level) { "\(message()) at=\(now)" }
    }

    // MARK: - Reading back

    /// Every retained run, newest first. The current run is included and marked.
    public func sessions() -> [DiagnosticsSession] {
        let currentURL = state.withLock { $0.session?.sink.url }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        return contents
            .filter { $0.pathExtension == "log" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .map { url in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
                return DiagnosticsSession(
                    id: url.lastPathComponent,
                    url: url,
                    startedAt: values?.creationDate ?? .distantPast,
                    byteCount: values?.fileSize ?? 0,
                    isCurrent: url.lastPathComponent == currentURL?.lastPathComponent,
                    crashSummary: Self.crashSummary(of: url)
                )
            }
    }

    /// The text of one session, for the on-screen viewer. Bounded by the sink's own byte cap, so
    /// this is safe to hold in memory.
    public func text(of session: DiagnosticsSession) -> String {
        (try? String(contentsOf: session.url, encoding: .utf8)) ?? ""
    }

    /// Writes every retained session into ONE file under `exportDirectory` and returns it, ready to
    /// hand to a share sheet (iOS) or the handoff server (tvOS). Newest run first — a support request
    /// is almost always about the most recent one.
    ///
    /// Regenerated on each call rather than cached: the current session keeps growing, and a stale
    /// export that stops just before the interesting part is worse than no export.
    public func exportReport() throws -> URL {
        let exportedAt = now()
        try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        let destination = exportDirectory
            .appendingPathComponent("Parallax-Diagnostics-\(Self.fileStampUTC(exportedAt)).txt")

        // Enumerated ONCE: `sessions()` scans the directory and reads every file looking for a crash
        // marker, so calling it per line of the header would re-read the whole store.
        let sessions = sessions()
        var report = "Parallax diagnostics export \(Self.iso8601UTC(exportedAt))\n"
        report += "sessions: \(sessions.count)\n"
        for session in sessions {
            report += "\n\n========================================\n"
            report += "session \(session.id)"
            report += session.isCurrent ? " (current)" : ""
            report += session.endedInCrash ? " [CRASHED]" : ""
            report += "\n========================================\n"
            report += text(of: session)
        }
        try report.write(to: destination, atomically: true, encoding: .utf8)
        return destination
    }

    /// Deletes every retained session except the one being written. The live file stays because its
    /// descriptor is held open (and by `CrashSentinel`) — unlinking it would leave the process
    /// writing to a file nobody can find.
    public func clear() {
        let currentURL = state.withLock { $0.session?.sink.url }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        for url in contents where url.lastPathComponent != currentURL?.lastPathComponent {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Session file bookkeeping

    /// Leads with a sortable timestamp so plain lexical ordering is chronological, and carries the
    /// pid so two launches in the same second can't collide on one file.
    private func newSessionFileName() -> String {
        "session-\(Self.fileStampUTC(now()))-\(getpid()).log"
    }

    private func pruneOldSessions(keeping current: URL) {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        let obsolete = contents
            .filter { $0.pathExtension == "log" && $0.lastPathComponent != current.lastPathComponent }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .dropFirst(max(0, retainedSessions - 1))
        for url in obsolete {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Scans a file for `CrashSentinel`'s marker and returns the line carrying it. Whole-file read is
    /// fine: the sink caps a session well below anything worth streaming.
    private static func crashSummary(of url: URL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8)).flatMap(crashSummary(in:))
    }

    /// The first line of a session's text that holds the crash marker.
    static func crashSummary(in text: String) -> String? {
        text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first { $0.contains(CrashSentinel.crashMarker) }
            .map(String.init)
    }

    // MARK: - Formatting

    private func sessionHeader() -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let bundleID = Bundle.main.bundleIdentifier ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString

        return """
        ================ Parallax diagnostics session ================
        started: \(Self.iso8601UTC(now()))
        app: \(version) (\(build))  bundle: \(bundleID)
        os: \(os)  model: \(Self.hardwareModel())
        pid: \(getpid())
        \(CrashSentinel.imageManifest())
        --- records: [+elapsed seconds] LEVEL [category] thread message ---
        """
    }

    /// `hw.machine` — the raw model identifier (`AppleTV14,1`, `iPhone17,1`). Read through `sysctl`
    /// rather than UIKit so this stays a plain Foundation package.
    ///
    /// In a simulator `hw.machine` reports the HOST's architecture (`arm64`), which reads as a
    /// nonsense device; the simulator publishes the model it is pretending to be in the environment
    /// instead, and using it keeps a simulator log from looking like it came from mystery hardware.
    private static func hardwareModel() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "\(simulated) (Simulator)"
        }
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else { return "?" }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &value, &size, nil, 0) == 0 else { return "?" }
        return String(validating: value.prefix { $0 != 0 }, as: UTF8.self) ?? "?"
    }

    /// `+SSSS.mmm` — seconds since the session started.
    private static func timestamp(_ elapsed: Duration) -> String {
        let components = elapsed.components
        let milliseconds = components.attoseconds / 1_000_000_000_000_000
        return String(format: "[+%7lld.%03lld]", components.seconds, milliseconds)
    }

    /// `main`, or the mach port of whichever thread this is. libsmb2's callbacks land on each
    /// connection's own thread, so "which thread" is often the difference between a normal teardown and a race.
    private static func threadLabel() -> String {
        Thread.isMainThread ? "main" : "t\(pthread_mach_thread_np(pthread_self()))"
    }

    private static func utcComponents(_ date: Date) -> tm {
        var t = time_t(floor(date.timeIntervalSince1970))
        var utc = tm()
        gmtime_r(&t, &utc)
        return utc
    }

    /// Pure-POSIX UTC `yyyyMMdd-HHmmss` stamp — avoids cold-loading ICU `DateFormatter` on the
    /// main thread during `ParallaxApp.init()`.
    private static func fileStampUTC(_ date: Date) -> String {
        let utc = utcComponents(date)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d",
            utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday,
            utc.tm_hour, utc.tm_min, utc.tm_sec
        )
    }

    /// Pure-POSIX UTC `yyyy-MM-dd'T'HH:mm:ss'Z'` stamp — avoids cold-loading ICU
    /// `ISO8601DateFormatter` on the main thread during `ParallaxApp.init()`.
    private static func iso8601UTC(_ date: Date) -> String {
        let utc = utcComponents(date)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02dZ",
            utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday,
            utc.tm_hour, utc.tm_min, utc.tm_sec
        )
    }
}

/// The log `becomeProcessLog()` named, which channels made without a log record into. A crash
/// handler is process-wide, so its log is too; nothing else in the process is.
let processLog = OSAllocatedUnfairLock<DiagnosticsLog?>(initialState: nil)
