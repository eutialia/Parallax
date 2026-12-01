import Foundation
import Observation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin

/// One saved file server's settings, behind `FileServerSettingsView`: the live share list merged with
/// the persisted selection, share toggles persisted in tap order, and removal of the whole server.
@Observable
@MainActor
public final class FileServerSettingsModel {
    public enum LoadState: Equatable {
        case loading
        case loaded([OfferedShare])
        /// `offersPasswordRecovery` marks the failures the saved password can explain — a lost
        /// Keychain slot, or a server that refused the sign-in. Those get the "Enter Password…"
        /// row beside Retry; a plain unreachable host doesn't, since re-typing a correct password
        /// wouldn't help.
        case failed(String, offersPasswordRecovery: Bool)
    }

    /// Where focus should land once the shares group settles.
    public enum ShareFocusTarget: Hashable {
        case row(String)
        case retry
    }

    /// What the connection pill says, from the share load.
    public enum Connection: Equatable {
        case connecting
        case failed
        case connected

        public var text: String {
            switch self {
            case .connecting: "Connecting…"
            case .failed: "Can't connect"
            case .connected: "Connected"
            }
        }
    }

    public let id: ServerID
    public let data: FileServerData
    public private(set) var loadState = LoadState.loading
    /// The set of share names currently toggled on (synced from persisted data on load).
    public private(set) var enabledShares: Set<String> = []

    /// The page's title and hero name.
    public var title: String { data.displayName }
    public var heroMeta: String { "\(data.kindName) · \(title)" }
    public var accountText: String { data.accountText }
    public var addressText: String { data.addressText }
    public var sharesTitle: String { data.sharesTitle }
    public var removeMessage: String { "\(title) will be removed from your libraries." }

    public var connection: Connection {
        switch loadState {
        case .loading: .connecting
        case .failed: .failed
        case .loaded: .connected
        }
    }

    /// The live shares, then the picked ones the server no longer offers. Empty until they load.
    public var rows: [ShareRow] {
        guard case .loaded(let shares) = loadState else { return [] }
        return ShareRow.rows(live: shares, picked: enabledShares)
    }

    /// Says how to drop an unavailable share exactly while one is listed.
    public var sharesFooter: String {
        let noun = data.shareNoun
        let base = "Choose which \(noun)s on this server appear as libraries in Parallax."
        return rows.contains(where: \.isUnavailable) ? base + " Turn off an unavailable \(noun) to remove its library." : base
    }

    /// What the group says once loaded with nothing to list.
    public var emptyText: String? {
        guard case .loaded = loadState, rows.isEmpty else { return nil }
        return "No \(data.shareNoun)s found on this server."
    }

    /// Where focus lands once the shares settle: the first row, or Retry after a failure. Nil while
    /// loading and when there is nothing to focus, so focus stays where the engine left it.
    public var focusTarget: ShareFocusTarget? {
        switch loadState {
        case .loading: nil
        case .loaded: rows.first.map { .row($0.name) }
        case .failed: .retry
        }
    }

    private let listShares: (FileServerRef) async throws -> [OfferedShare]
    private let serverStore: ServerStore
    private let router: AppRouter
    private let routeToSources: () async -> Void
    private let forgetArtwork: (ServerID) async -> Void
    /// Serialises share-toggle writes so rapid taps persist in tap order — an unordered `Task` per
    /// tap can let a stale snapshot land last, desyncing the store from the on-screen circles.
    private var saveTask: Task<Void, Never>?
    /// Monotonic token so only the LATEST share load may write state. Retry stays tappable while a
    /// load runs, so two loads can overlap — and they resolve in arrival order, not start order, so
    /// without this an older answer can land last and show a stale list (or a failure the newer,
    /// successful load already cleared).
    private var loadGeneration = 0

    init(
        id: ServerID,
        data: FileServerData,
        listShares: @escaping (FileServerRef) async throws -> [OfferedShare],
        serverStore: ServerStore,
        router: AppRouter,
        forgetArtwork: @escaping (ServerID) async -> Void,
        routeToSources: @escaping () async -> Void
    ) {
        self.id = id
        self.data = data
        self.listShares = listShares
        self.serverStore = serverStore
        self.router = router
        self.forgetArtwork = forgetArtwork
        self.routeToSources = routeToSources
    }

    public func loadShares() async {
        loadGeneration += 1
        let generation = loadGeneration
        loadState = .loading
        let host = data.host
        do {
            let fetched = try await listShares(FileServerRef(id: id, data: data))
            let sorted = ShareRow.byName(fetched)
            // Seed the toggles from the LIVE store, not the navigation snapshot: the server is
            // captured when the row is tapped and the parent's list isn't refreshed on a toggle, so
            // re-entering this screen after toggling would otherwise revert the circles to the
            // stale snapshot.
            let persisted = await persistedShares()
            guard generation == loadGeneration, !Task.isCancelled else { return }
            enabledShares = persisted
            loadState = .loaded(sorted)
        } catch {
            // A disappearing view cancels this task; its error must not paint a stale failure state
            // over whatever the next appearance loads.
            guard !Task.isCancelled else { return }
            // One classification for both throw sites: the password read already yields a
            // typed AppError (lost Keychain slot — never reached the server), and the listing's raw
            // POSIX failures go through the shared mapper. Either way, auth-shaped faults get the
            // credential recovery instead of a generic host message that reads as connectivity.
            let appError = (error as? AppError) ?? FileSource.mapShareListError(error, host: host)
            let message: String
            // Both auth shapes are recoverable in place: the slot was lost, or the stored password
            // is stale. Either way the fix is re-entering it, not deleting the server.
            var offersPasswordRecovery = true
            switch appError {
            case .auth(.credentialUnavailable):
                message = appError.userMessage
            case .auth:
                message = "\(host) rejected the sign-in. Enter the password again to reconnect."
            case .source(let failure) where failure.explainsItself:
                message = failure.userMessage
                offersPasswordRecovery = false
            default:
                message = "Couldn't load shares from \(host)."
                offersPasswordRecovery = false
            }
            guard generation == loadGeneration else { return }
            loadState = .failed(message, offersPasswordRecovery: offersPasswordRecovery)
        }
    }

    public func toggle(_ name: String) {
        let wasOn = enabledShares.contains(name)
        if wasOn { enabledShares.remove(name) } else { enabledShares.insert(name) }
        let snapshot = enabledShares.sorted()
        let (id, store, router) = (id, serverStore, router)
        // Chain off the previous write so concurrent toggles persist in tap order — an independent
        // Task per tap isn't ordered, so a stale snapshot could land last and desync the store.
        let previous = saveTask
        saveTask = Task {
            await previous?.value
            do {
                try await store.setShares(snapshot, for: id)
                // The source set is unchanged, so no fingerprint sees a share change: bump so the
                // sidebar rebuilds its merged library list now.
                router.bumpLibraryRevision()
            } catch {
                // Persist failed — revert the optimistic toggle so the circle matches what's stored.
                if wasOn { enabledShares.insert(name) } else { enabledShares.remove(name) }
            }
        }
    }

    /// Removes the server, its Keychain password, its libraries and its thumbnails, then
    /// re-routes: removing the last source falls back to login.
    public func remove() async {
        do {
            try await serverStore.remove(id)
        } catch {
            Log.persistence.error("removing file server \(self.id.rawValue) failed: \(error.localizedDescription)")
        }
        await forgetArtwork(id)
        await routeToSources()
    }

    /// The shares currently persisted for this server, read fresh from the store (the source of
    /// truth). Falls back to the navigation snapshot if the server was removed out from under us.
    private func persistedShares() async -> Set<String> {
        let current = await serverStore.servers.first { $0.id == id }
        if let current = current?.kind.fileServer { return Set(current.shares) }
        return Set(data.shares)
    }
}
