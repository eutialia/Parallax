import Foundation
import Observation
import os
import ParallaxCore
import ParallaxJellyfin

@Observable
@MainActor
public final class SettingsViewModel {
    public private(set) var sessions: [Session] = []
    public private(set) var fileServers: [PersistedServer] = []
    /// Jellyfin servers whose persisted row survives but whose Keychain token was lost (bundle-id/
    /// access-group change, device migration) — rendered as signed-out rows so they never ghost
    /// invisibly; re-signing-in heals them in place, removal discards them.
    public private(set) var signedOutServers: [PersistedServer] = []
    private let app: AppModel

    /// Starts from the servers the app last routed on, so the list and the Connect screen open
    /// showing what is saved rather than changing under the user once `refresh()` lands.
    public init(app: AppModel) {
        self.app = app
        if let sources = app.sources { show(sources) }
    }

    public func refresh() async {
        show(await app.services.serverStore.sourceReading)
    }

    private func show(_ sources: SourceReading) {
        sessions = sources.sessions
        fileServers = sources.servers.filter { $0.kind.fileServer != nil }
        signedOutServers = sources.signedOutJellyfinServers
    }

    public var offersJellyfinSave: Bool { !sessions.isEmpty }

    public var jellyfinRows: [JellyfinServerRow] { sessions.map { JellyfinServerRow(session: $0) } }
    public var signedOutRows: [SignedOutServerRow] { signedOutServers.compactMap { SignedOutServerRow($0) } }

    /// The Connect screen's group of servers to sign back in to, above the ways to add one.
    public var signedOutGroup: RowGroup<SignedOutServerRow>? {
        RowGroup(
            title: "Signed Out",
            footer: "Parallax still has these servers, but not a valid sign-in for them.",
            rows: signedOutRows
        )
    }
    public var fileServerRows: [FileServerRow] {
        fileServers.compactMap { server in
            server.kind.fileServer.map { FileServerRow(ref: FileServerRef(id: server.id, data: $0)) }
        }
    }

    /// The Connect screen's line under the brand: a greeting on first run, and the way back when a
    /// saved server lost its sign-in.
    public var connectSubtitle: String {
        signedOutServers.isEmpty ? "Choose how to connect" : "Sign back in, or add another source"
    }

    /// Discards a signed-out Jellyfin row. The active session and the login/home boundary can't
    /// move (the row had no session), but the router still has to be re-pointed: its
    /// `sourceSetIdentity` fingerprints EVERY persisted row, signed-out ones included, so skipping
    /// this leaves the roots' reload token describing a server that no longer exists.
    public func removeSignedOutServer(_ id: ServerID) async {
        await app.removeServer(id)
        await refresh()
    }

    /// Signs out of the server and drops it from the list. Returns why it did not fully take
    /// effect, or nil when it did; the page that asked shows it, and nothing else does.
    @discardableResult
    public func signOut(_ session: Session) async -> String? {
        let failure: String?
        do {
            try await app.services.sessionManager.signOut(session)
            failure = nil
        } catch let error as AppError {
            Log.auth.error("Settings signOut failed for \(session.serverName): \(error.userMessage)")
            failure = "Couldn’t fully sign out of \(session.serverName): \(error.userMessage)"
        } catch {
            Log.auth.error("Settings signOut unexpected for \(session.serverName): \(String(describing: type(of: error)))")
            failure = "Couldn’t fully sign out of \(session.serverName). Try again."
        }
        await syncRouterToSources()
        return failure
    }

    /// Called after the add-server flow signs in. The new server may have become active (first
    /// sign-in) or may not (a SECOND Jellyfin server leaves the first active) — either way the
    /// source set changed, and `syncRouterToSources` carries both cases.
    public func didAddServer() async {
        await syncRouterToSources()
    }

    /// Reload the list, then hand the router one fresh read of the whole source configuration: no
    /// Jellyfin session left routes to login UNLESS a file-server source remains (then file-server-only home);
    /// otherwise the store's fallback active server, with a tab remount so the screens leave the
    /// previous server's content.
    ///
    /// The snapshot is read from the store rather than assembled from this view model's local
    /// `sessions`/`fileServers`: those describe what the LIST shows, and reconstructing the router's
    /// input from them is what let the two disagree. Adding a second Jellyfin server changed
    /// neither the active session nor file-server presence, so the reconstructed value was identical to the
    /// previous one and the roots never rebuilt — the new server's libraries stayed missing until
    /// the next launch. `setIdentity` inside the snapshot is what makes that case visible.
    private func syncRouterToSources() async {
        await refresh()
        await app.routeToSources()
    }
}
