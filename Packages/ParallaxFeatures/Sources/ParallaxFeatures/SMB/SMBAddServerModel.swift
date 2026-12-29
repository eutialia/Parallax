import Foundation
import Observation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin

/// The add-SMB-server flow behind `SMBLoginView` and `LibraryPickerView`: collect host +
/// credentials, validate them by enumerating shares, let the user pick which shares to mount, and
/// save the server.
@Observable
@MainActor
public final class SMBAddServerModel {
    public var host = ""
    public var username = ""
    public var password = ""
    /// Defaulted, not user-editable — the form drops the Domain field (4 fields per the handoff);
    /// WORKGROUP covers the overwhelming common case and the connection still passes it through.
    public var domain = "WORKGROUP"

    public private(set) var connectionError: String?
    /// The single source of the connecting state — every exit path (success, error, timeout,
    /// cancel) resets this ONE value.
    public private(set) var isConnecting = false
    /// What the validated connection listed, for the share picker.
    public private(set) var discoveredShares: [OfferedShare] = []
    /// Drives the pushed share picker.
    public var showShareSelector = false

    public private(set) var selectedShares: Set<String> = []
    public private(set) var isSaving = false
    public private(set) var saveError: String?

    /// Host is required; the account is optional (blank = guest, per the handoff footer).
    public var canConnect: Bool {
        !Self.host(from: host).isEmpty && !isConnecting
    }

    /// The form's one button: Connect, or Cancel while connecting.
    public var primaryTitle: String { isConnecting ? "Cancel" : "Connect" }
    /// Off only while idle with no host: never while connecting, where it is the way out.
    public var isPrimaryEnabled: Bool { isConnecting || canConnect }

    public func primaryAction() {
        if isConnecting { cancelConnect() } else { connect() }
    }

    /// The return key on the last field: connects when the form is complete.
    public func submitIfReady() {
        guard canConnect else { return }
        connect()
    }

    public var shareRows: [ShareRow] { ShareRow.rows(live: discoveredShares, picked: selectedShares) }
    public var addButtonTitle: String { ShareRow.addTitle(picked: selectedShares.count, noun: "share") }
    public var canSave: Bool { !selectedShares.isEmpty && !isSaving }

    /// The host as typed, without the spaces around it, an `smb://` scheme or a trailing slash.
    nonisolated static func host(from text: String) -> String {
        var host = text.trimmingCharacters(in: .whitespaces)
        if host.lowercased().hasPrefix("smb://") { host = String(host.dropFirst("smb://".count)) }
        while host.hasSuffix("/") { host.removeLast() }
        return host
    }

    private let listShares: @Sendable (SMBCredentials) async throws -> [OfferedShare]
    private let serverStore: ServerStore
    private let discovery: SMBBonjourDiscovery
    private let lifecycle: AppLifecycle
    private let clock: any Clock<Duration>
    private let onSaved: () async -> Void

    /// The in-flight connection test. Held so backing out or a fresh tap can CANCEL it — without a
    /// handle the connect was fire-and-forget and couldn't be stopped, so a slow/dead host wedged
    /// the spinner with no way out.
    private var connectTask: Task<Void, Never>?
    /// Failsafe over the whole connect attempt. The lister already bounds every request, yet a
    /// device run once spun forever — so the attempt is ALSO bounded here, above every layer this
    /// model awaits.
    private var watchdogTask: Task<Void, Never>?
    /// Diagnostic breadcrumb: the last stage the connect attempt reached, logged when the watchdog
    /// fires.
    @ObservationIgnored private var stage = "idle"

    init(
        listShares: @escaping @Sendable (SMBCredentials) async throws -> [OfferedShare],
        serverStore: ServerStore,
        discovery: SMBBonjourDiscovery,
        lifecycle: AppLifecycle,
        clock: any Clock<Duration>,
        onSaved: @escaping () async -> Void
    ) {
        self.listShares = listShares
        self.serverStore = serverStore
        self.discovery = discovery
        self.lifecycle = lifecycle
        self.clock = clock
        self.onSaved = onSaved
    }

    // MARK: - Bonjour discovery

    /// The SMB hosts Bonjour sees, for the form's picker rows.
    public var discoveredServers: [SMBDiscoveredServer] { discovery.discovered }

    /// The hosts Bonjour sees, offered above the form's fields.
    public var discoveredGroup: RowGroup<SMBDiscoveredServer>? {
        RowGroup(
            title: "Discovered",
            footer: "These addresses only work on this network. To connect from elsewhere, like over a VPN, enter the server’s IP address or DNS name instead.",
            rows: discoveredServers
        )
    }

    /// Fills the form with a host Bonjour found.
    public func pick(_ server: SMBDiscoveredServer) {
        host = server.host
    }

    /// Browses while the form is up; ending the calling task stops the browse. Each activation
    /// starts the browse afresh, so one that failed while the scene was away runs again.
    public func discoverServers() async {
        var seen = lifecycle.activations
        discovery.start()
        defer { discovery.stop() }
        for await count in Observations({ self.lifecycle.activations }) where count != seen {
            seen = count
            discovery.restart()
        }
    }

    public func connect() {
        let trimHost = Self.host(from: host)
        let trimUser = username.trimmingCharacters(in: .whitespaces)

        connectionError = nil
        isConnecting = true
        stage = "queued"
        let credentials = SMBCredentials(host: trimHost, username: trimUser, password: password, domain: domain)

        // Replace any prior in-flight attempt and HOLD the handle so Cancel / leaving the form can
        // stop it. Post-`await` writes are gated on `!Task.isCancelled` so a backed-out attempt
        // never resurrects the spinner or pushes the share selector over a dismissed form.
        connectTask?.cancel()
        connectTask = Task { [listShares] in
            do {
                stage = "listing-shares"
                let shares = try await listShares(credentials)
                stage = "listed(\(shares.count))"
                guard !Task.isCancelled else { return }
                // A server can enumerate ZERO visible shares (everything hidden/admin —
                // `listShares` filters `$` shares). Pushing the picker then strands the tvOS
                // focus engine on a screen whose only control is the disabled Add button — no
                // focusable element, dead remote. Surface it as an inline error instead.
                guard !shares.isEmpty else {
                    connectionError = "\(trimHost) has no shares to add. Check the server’s shared folders."
                    finishConnecting()
                    return
                }
                // Adopt the validated (trimmed) values so what we persist EXACTLY matches what
                // connected — a stray space would otherwise reconnect to a different host and fail.
                // Password + domain are left as typed: those are exactly what the connection used.
                host = trimHost
                username = trimUser
                discoveredShares = ShareRow.byName(shares)
                selectedShares = []
                saveError = nil
                showShareSelector = true
            } catch {
                stage = "threw"
                guard !Task.isCancelled else { return }
                // Never expose the password in the error message.
                connectionError = "Couldn’t connect to \(trimHost). Check the host and credentials."
            }
            finishConnecting()
        }

        watchdogTask?.cancel()
        watchdogTask = Task { [clock] in
            try? await clock.sleep(for: signInTimeLimit)
            guard !Task.isCancelled, isConnecting else { return }
            connectTask?.cancel()
            connectTask = nil
            isConnecting = false
            Log.network.notice("SMB connect timed out at stage \(self.stage, privacy: .public)")
            connectionError = "Timed out. Check the host and try again."
        }
    }

    /// Abort an in-flight connection test and reset the form so the user isn't stranded on the
    /// spinner.
    public func cancelConnect() {
        connectTask?.cancel()
        connectTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        isConnecting = false
    }

    public func toggleShare(_ name: String) {
        if selectedShares.contains(name) { selectedShares.remove(name) } else { selectedShares.insert(name) }
    }

    /// Saves the server with the chosen shares and re-routes: a first source saved while logged
    /// out moves the app onto SMB-only home. Returns whether it saved.
    public func save() async -> Bool {
        guard canSave else { return false }
        isSaving = true
        saveError = nil
        do {
            try await serverStore.addFileServer(
                .smb(SMBServerData(host: host, username: username, domain: domain, shares: selectedShares.sorted())),
                password: password
            )
        } catch {
            saveError = "Couldn’t save the shares. Try again."
            isSaving = false
            return false
        }
        await onSaved()
        return true
    }

    private func finishConnecting() {
        isConnecting = false
        watchdogTask?.cancel()
    }
}
