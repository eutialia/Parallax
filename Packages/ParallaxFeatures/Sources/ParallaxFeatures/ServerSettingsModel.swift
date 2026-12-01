import Foundation
import Observation
import ParallaxJellyfin

/// What the per-server settings page shows beyond the saved session: whether the server answers, its
/// version, and how many of its libraries are visible.
@Observable
@MainActor
public final class ServerSettingsModel {
    /// Point-in-time reachability of the server, derived from the public-info probe.
    public enum ConnectionStatus { case checking, connected, offline }

    public private(set) var status: ConnectionStatus = .checking
    /// Fetched server version ("12.2.0"); nil until the probe lands, and after a failed one.
    public private(set) var version: String?
    /// "4 of 6" / "All" summary for the Visible Libraries row.
    public private(set) var visibleSummary = "All"
    /// Why this server's removal did not fully take effect. Only this page shows it.
    public private(set) var removeError: String?

    public var title: String { session.serverName }
    public var heroMeta: String { "Jellyfin · \(session.user.name)" }
    public var host: String { session.displayHost }
    public var statusText: String {
        switch status {
        case .checking: "Checking…"
        case .connected: "Connected"
        case .offline: "Offline"
        }
    }
    public var versionText: String { version.map { "Jellyfin \($0)" } ?? "—" }
    public var removeMessage: String { "\(session.serverName) will be removed from your servers." }

    private let session: Session
    private let app: AppModel

    public init(session: Session, app: AppModel) {
        self.session = session
        self.app = app
    }

    /// Fetch the server version + reachability from the unauthenticated public-info endpoint. A thrown
    /// request (offline / wrong host) flips the pill to "Offline"; the version stays nil.
    public func probeServer() async {
        let client = await app.services.clientFactory.make(serverURL: session.serverURL)
        do {
            version = try await client.serverVersion()
            status = .connected
        } catch {
            status = .offline
        }
    }

    /// Signs out of this server through the settings list. Returns whether it is gone, so the page
    /// can close; on failure the page stays and says why.
    public func remove(from settings: SettingsViewModel) async -> Bool {
        removeError = await settings.signOut(session)
        return removeError == nil
    }

    /// Keeps the Visible Libraries summary current for as long as the page is up: a visibility
    /// change moves the source set's revision, which re-runs the count.
    public func run() async {
        await app.forEachSourceChange { await self.loadLibrarySummary() }
    }

    /// Compute the "N of M" / "All" Visible Libraries summary from the server's collections + hidden set.
    /// A fetch failure leaves the previous label (the row stays useful even if the server is briefly down).
    private func loadLibrarySummary() async {
        let hidden = await app.services.serverStore.hiddenCollectionIDs(for: session.id)
        guard let collections = try? await app.services.jellyfinLibraryRepoFactory(session).collections() else { return }
        // A newer revision (e.g. rapid visibility toggles) cancels this pass; don't let a stale fetch
        // that resolved after the cancel overwrite the fresher summary the newer task already wrote.
        guard !Task.isCancelled else { return }
        let total = collections.count
        let visible = collections.filter { !hidden.contains($0.id.rawValue) }.count
        visibleSummary = (total == 0 || visible == total) ? "All" : "\(visible) of \(total)"
    }
}
