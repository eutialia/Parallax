import ParallaxCore
import ParallaxFeatures
import SwiftUI
#if !os(tvOS)
import CoreTransferable
import UniformTypeIdentifiers
#endif

/// Settings → Diagnostics: the retained on-device log, browsable and exportable from the device that
/// wrote it.
///
/// **Why this is a shipping screen and not a DEBUG one.** The failures it exists for happen where a
/// debugger cannot go — an Apple TV that slept, dropped its Xcode session, and crashed on the wake.
/// A Debug-only screen would be unreachable in exactly the build people are running when it happens.
///
/// **Sharing differs per platform because the platforms differ.** iOS/iPadOS get the system share
/// sheet. tvOS has none — `ShareLink` is `@available(tvOS, unavailable)` and
/// `UIActivityViewController` is `__TVOS_PROHIBITED`, and there is no Files app, AirDrop or
/// pasteboard behind them — so it serves the file over the LAN instead and shows the address
/// (`DiagnosticsHandoffView`). The on-screen viewer is the fallback on both.
///
/// The shell over `DiagnosticsModel`: hands plain values to `DiagnosticsContentView`, which is what
/// the previews render.
struct DiagnosticsView: View {
    let app: AppModel
    @State private var model: DiagnosticsModel
    @State private var isConfirmingClear = false

    init(app: AppModel) {
        self.app = app
        _model = State(initialValue: app.makeDiagnostics())
    }

    var body: some View {
        DiagnosticsContentView(
            savedRuns: model.savedRuns,
            loggingValue: model.loggingValue,
            onToggleLogging: { model.toggleLogging() },
            onDeleteLogs: { isConfirmingClear = true },
            export: { [model] in try await model.export() },
            onFlushSMBConnections: flushSMBConnections,
            onTriggerTestCrash: triggerTestCrash
        )
        #if !os(tvOS)
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await model.reload() }
        .confirmationDialog(
            "Delete saved logs?", isPresented: $isConfirmingClear, titleVisibility: .visible
        ) {
            Button("Delete Logs", role: .destructive) {
                Task { await model.deleteLogs() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes every saved log except this run’s. Nothing else is affected.")
        }
    }

    /// Runs the foreground pool flush ON DEMAND, so the operation the post-resume watchdog kill
    /// hangs on can be reproduced without the browse-then-background-then-return dance.
    ///
    /// The real trigger fires only from a VISIBLE `FileBrowseView` returning to the foreground, which
    /// makes it awkward to hit deliberately and impossible to hit repeatedly. This runs the identical
    /// closure, so the log gets the same `flushIdle` + `→/← disconnectShare` records with their
    /// elapsed times — which is what tells us whether those disconnects hang, with or without the
    /// watchdog actually firing. Debug builds only: it exists to test a hypothesis, not to be used.
    private var flushSMBConnections: (() -> Void)? {
        #if DEBUG
        return {
            Task { await model.flushSMBConnections() }
        }
        #else
        return nil
        #endif
    }

    /// Faults on purpose, to prove the crash pipeline still works.
    ///
    /// `CrashSentinel` fails SILENTLY: if anything linked in replaces our signal dispositions, a real
    /// crash leaves a log that simply stops with no marker — which reads as "the app wasn't killed",
    /// the exact wrong conclusion. `recordCrashHandlerState()` reports that the handlers are
    /// installed, but only firing one proves the whole chain — handler, backtrace, unbuffered write,
    /// and the next launch flagging the session. Debug builds only.
    private var triggerTestCrash: (() -> Void)? {
        #if DEBUG
        return { AppDiagnostics.triggerTestCrash() }
        #else
        return nil
        #endif
    }
}

/// Pure, previewable presentation of the Diagnostics screen — the same split `SettingsContentView`
/// uses, so the layout (including the crash row, which is hard to produce on demand) renders in a
/// `#Preview` with mock sessions.
struct DiagnosticsContentView: View {
    let savedRuns: DiagnosticsModel.SavedRuns
    let loggingValue: String
    let onToggleLogging: () -> Void
    let onDeleteLogs: () -> Void
    /// The report Share Logs hands over, read when the share is performed.
    let export: @Sendable () async throws -> DiagnosticsExportFile
    /// Debug-only probes; both nil in Release, where the section is absent entirely.
    var onFlushSMBConnections: (() -> Void)? = nil
    var onTriggerTestCrash: (() -> Void)? = nil

    var body: some View {
        SettingsScaffold(showsBrand: false) {
            shareSection
            sessionsSection
            settingsSection
            probesSection
        }
    }

    @ViewBuilder
    private var probesSection: some View {
        if onFlushSMBConnections != nil || onTriggerTestCrash != nil {
            SettingsGroup(
                title: "Probes",
                footer: "Flush runs the same connection teardown the app performs when it returns to the foreground, and records how long each disconnect takes. Test Crash faults on purpose to verify crash capture — the saved logs survive it, which is the point."
            ) {
                if let onFlushSMBConnections {
                    SettingsListRow(
                        systemImage: "bolt.horizontal",
                        title: "Flush SMB Connections",
                        action: onFlushSMBConnections
                    )
                }
                if let onTriggerTestCrash {
                    SettingsListRow(
                        systemImage: "exclamationmark.triangle",
                        title: "Trigger Test Crash",
                        action: onTriggerTestCrash
                    )
                }
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var shareSection: some View {
        SettingsGroup(title: "Share", footer: Self.shareFooter) {
            #if os(tvOS)
            NavigationLink(value: SettingsView.Route.diagnosticsHandoff) {
                SettingsRowLabel(
                    systemImage: "wifi",
                    title: "Send to Another Device",
                    accessory: .chevron
                )
            }
            .tvListRowButton()
            #else
            ShareLink(item: DiagnosticsExport(export: export), preview: SharePreview("Parallax Diagnostics")) {
                SettingsRowLabel(
                    systemImage: "square.and.arrow.up",
                    title: "Share Logs",
                    isAccent: true
                )
            }
            .buttonStyle(.plain)
            #endif
        }
    }

    private static var shareFooter: String {
        #if os(tvOS)
        "Serves the logs over your local network so you can open them on a phone or computer."
        #else
        "Exports every saved run as one text file. Server and share names are included; folder and file names, passwords and tokens are not."
        #endif
    }

    @ViewBuilder
    private var sessionsSection: some View {
        SettingsGroup(title: "Saved Runs", footer: savedRunsFooter) {
            switch savedRuns {
            case .none(let note):
                SettingsListRow(systemImage: "doc.text", title: "No Saved Logs", value: note)
            case .runs(let rows, _):
                ForEach(rows) { row in
                    NavigationLink(value: SettingsView.Route.diagnosticsSession(row.session)) {
                        SettingsRowLabel(
                            systemImage: row.endedInCrash ? "exclamationmark.triangle" : "doc.text",
                            title: row.title,
                            subtitle: row.subtitle,
                            accessory: .chevron,
                            isDestructive: row.endedInCrash
                        )
                    }
                    .tvListRowButton()
                }
            }
        }
    }

    private var savedRunsFooter: String? {
        if case .runs(_, let footer) = savedRuns { footer } else { nil }
    }

    @ViewBuilder
    private var settingsSection: some View {
        SettingsGroup(
            title: "Settings",
            footer: "Logging records what the app was doing — connections, screens, and errors — so a crash can be explained afterwards."
        ) {
            SettingsListRow(
                systemImage: "text.append",
                title: "Save Logs on This Device",
                value: loggingValue,
                action: onToggleLogging
            )
            SettingsListRow(
                systemImage: "trash",
                title: "Delete Saved Logs",
                role: .destructive,
                action: onDeleteLogs
            )
        }
    }
}

#if !os(tvOS)
/// The export as a `Transferable` FILE, produced when the share is actually performed rather than
/// when the screen appears.
///
/// That laziness is the point: the current run keeps appending while this screen is open, so an
/// export prepared up front would stop just short of whatever the person is trying to report.
/// `FileRepresentation` is the documented way to defer preparation — see `ShareLink`'s note about
/// asynchronous content — and it also gives the share sheet a real file, which is what AirDrop, Mail
/// and Messages need in order to offer themselves at all.
private struct DiagnosticsExport: Transferable {
    let export: @Sendable () async throws -> DiagnosticsExportFile

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { item in
            let file = try await item.export()
            let url = URL.temporaryDirectory.appending(path: file.fileName)
            try file.payload.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
#endif

// MARK: - Previews

#Preview("Diagnostics — with a crash") {
    NavigationStack {
        DiagnosticsContentView(
            savedRuns: .runs([
                DiagnosticsSession(
                    id: "a", url: URL(fileURLWithPath: "/a"),
                    startedAt: .now, byteCount: 12_400, isCurrent: true, crashSummary: nil
                ),
                DiagnosticsSession(
                    id: "b", url: URL(fileURLWithPath: "/b"),
                    startedAt: .now.addingTimeInterval(-3600), byteCount: 88_100, isCurrent: false,
                    crashSummary: "*** PARALLAX CRASH *** signal=SIGSEGV code=2 address=0x1"
                ),
                DiagnosticsSession(
                    id: "c", url: URL(fileURLWithPath: "/c"),
                    startedAt: .now.addingTimeInterval(-86_400), byteCount: 4_200, isCurrent: false,
                    crashSummary: nil
                ),
            ].map(DiagnosticsRunRow.init), footer: "Newest first. The last 5 runs are kept."),
            loggingValue: "On",
            onToggleLogging: {},
            onDeleteLogs: {},
            export: { DiagnosticsExportFile(fileName: "diagnostics.txt", payload: Data()) }
        )
    }
    .background(BackgroundField.style)
}

#Preview("Diagnostics — empty, logging off") {
    NavigationStack {
        DiagnosticsContentView(
            savedRuns: .none(note: "Logging off"),
            loggingValue: "Off",
            onToggleLogging: {},
            onDeleteLogs: {},
            export: { DiagnosticsExportFile(fileName: "diagnostics.txt", payload: Data()) }
        )
    }
    .background(BackgroundField.style)
}
