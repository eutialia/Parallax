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
    /// Surfaces the most recent sign-out failure so the UI can show the user that their
    /// action did not fully take effect. Set at the start of `signOut` (cleared) and only
    /// on failure — `refresh()` deliberately leaves it alone so the message survives the
    /// post-action reload (a fresh panel open builds a new view model, so it never leaks).
    public private(set) var signOutErrorMessage: String?

    private let app: AppModel

    public init(app: AppModel) {
        self.app = app
    }

    public func refresh() async {
        let serverStore = app.services.serverStore
        sessions = await serverStore.sessions
        fileServers = await serverStore.servers.filter {
            if $0.kind.fileServer != nil { return true }
            return false
        }
        signedOutServers = await serverStore.signedOutJellyfinServers
    }

    /// Discards a signed-out Jellyfin row. The active session and the login/home boundary can't
    /// move (the row had no session), but the router still has to be re-pointed: its
    /// `sourceSetIdentity` fingerprints EVERY persisted row, signed-out ones included, so skipping
    /// this leaves the roots' reload token describing a server that no longer exists.
    public func removeSignedOutServer(_ id: ServerID) async {
        await app.removeServer(id)
        await refresh()
    }

    public func signOut(_ session: Session) async {
        signOutErrorMessage = nil
        do {
            try await app.services.sessionManager.signOut(session)
        } catch let error as AppError {
            Log.auth.error("Settings signOut failed for \(session.serverName): \(error.userMessage)")
            signOutErrorMessage = "Couldn't fully sign out of \(session.serverName): \(error.userMessage)"
        } catch {
            Log.auth.error("Settings signOut unexpected for \(session.serverName): \(String(describing: type(of: error)))")
            signOutErrorMessage = "Couldn't fully sign out of \(session.serverName). Try again."
        }
        await syncRouterToSources()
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
