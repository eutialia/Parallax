import Foundation
import Observation
import os
import ParallaxCore
import ParallaxJellyfin

@Observable
@MainActor
public final class HomeViewModel {
    public enum LoadState: Equatable {
        case idle, loading, loaded, failed(String)
    }

    /// One Jellyfin server's feed surface, paired with the source tag its items get. The view model
    /// holds several of these rather than a single repo: Home aggregates every signed-in server.
    struct Feed: Sendable {
        let source: LibrarySource
        let repo: LibraryRepository

        init(session: Session, repo: LibraryRepository) {
            self.source = .jellyfin(session)
            self.repo = repo
        }

        /// One feed per signed-in Jellyfin server, in the store's order. Repos are built
        /// concurrently — the factory hops an actor per session.
        static func all(
            for sessions: [Session],
            repoFactory: @Sendable @escaping (Session) async -> LibraryRepository
        ) async -> [Feed] {
            // Only the repo build runs off-actor; the `Feed` itself is assembled back here.
            // `Feed.init` is MainActor-isolated (nested in a `@MainActor` type), so constructing it
            // inside the child task is an isolation violation the compiler already warns about.
            await withTaskGroup(of: (Int, Session, LibraryRepository).self) { group in
                for (index, session) in sessions.enumerated() {
                    group.addTask { (index, session, await repoFactory(session)) }
                }
                var out: [(Int, Session, LibraryRepository)] = []
                for await result in group { out.append(result) }
                return out.sorted { $0.0 < $1.0 }.map { Feed(session: $0.1, repo: $0.2) }
            }
        }
    }

    public private(set) var state: LoadState = .idle
    public private(set) var heroFeed: [SourcedHeroEntry] = []
    /// One width reserve for every hero page's play pill, so paging never resizes it.
    public var heroPlayReserveTitle: String {
        let episodes = heroFeed.compactMap { sourced -> Episode? in
            if case .episode(let episode) = sourced.entry.playTarget { episode } else { nil }
        }
        return ItemPlayButtonLabel.episodeReserveTitle(
            seasons: episodes.compactMap(\.parentIndexNumber),
            episodes: episodes.compactMap(\.indexNumber)
        )
    }
    public var showsHero: Bool { !heroFeed.isEmpty }
    /// Whether the hero pages: its dots, its swipe, and the Apple TV chevron to the next page.
    public var heroPages: Bool { heroFeed.count > 1 }
    public static let heroNextPageLabel = "Next featured item"

    /// What Home says when it has nothing to show: no hero, nothing in progress, nothing up next.
    public var emptyState: (title: String, message: String)? {
        hasContent ? nil : ("Nothing Here Yet", "Play something from your library and it will appear here.")
    }

    public private(set) var continueWatching: [SourcedItem] = []
    public private(set) var nextUp: [SourcedItem] = []

    /// Continue Watching, then Next Up, each listed only with something on it.
    public var shelves: [HomeShelfSection] {
        [
            HomeShelfSection(shelf: .continueWatching, title: "Continue Watching", items: continueWatching),
            HomeShelfSection(shelf: .nextUp, title: "Next Up", items: nextUp),
        ].filter { !$0.items.isEmpty }
    }
    /// The network pass that owns the shelves right now. One pass at a time: a `load()` supersedes
    /// whatever is running, and a pass that has been superseded commits nothing when it lands.
    private enum Activity: Equatable {
        case idle
        /// A full `load()`. With cached content on screen `state` stays `.loaded` through it, so
        /// this — not `.loading` — is what keeps `refresh()` from interleaving and losing its
        /// fresher progress data to the pass's older fan-out. `refreshAfter`: a `refresh()`
        /// arrived mid-pass, drained once it lands so the re-pull runs against what it committed.
        case loading(pass: UInt, refreshAfter: Bool)
        /// `refresh()` re-pulling the progress shelves. `queued`: another `refresh()` arrived
        /// mid-pass; the running one may have started before the change that asked, so it runs
        /// once more instead of dropping the request.
        case refreshing(pass: UInt, queued: Bool)

        var pass: UInt? {
            switch self {
            case .idle: nil
            case .loading(let pass, _), .refreshing(let pass, _): pass
            }
        }
    }

    private var activity = Activity.idle
    private var passes: UInt = 0

    /// True while `refresh()` re-pulls the progress-driven shelves in the background.
    /// The view dims + crossfades them (the library grid's stale-while-revalidate recipe)
    /// instead of dropping back to a skeleton.
    public var isRefreshing: Bool { if case .refreshing = activity { true } else { false } }
    public private(set) var favoriteErrorMessage: String?
    public static let favoriteErrorTitle = "Couldn’t Update Favorite"

    /// Drives the favorite-failure alert. The view binds `$vm.isShowingFavoriteError`;
    /// dismissing it (set to false) clears the message — no inline `Binding(get:set:)` in the view.
    public var isShowingFavoriteError: Bool {
        get { favoriteErrorMessage != nil }
        set { if !newValue { favoriteErrorMessage = nil } }
    }

    /// Showing the blocking full-screen failure with no content — the state an offline→online
    /// recovery should re-`load()`. Offline recovery acts on it.
    public var isStalled: Bool { if case .failed = state { true } else { false } }

    /// Servers whose slice failed the last `load()` while at least one other server answered.
    /// Home stays `.loaded` in that case (one dead server must not blank a working screen), so
    /// `isStalled` is false and nothing would ever re-pull them — the sidebar repairs itself per
    /// source, and Home has to as well or a server that was down at launch stays missing from the
    /// shelves until the app is relaunched.
    private(set) var failedSourceIDs: Set<MediaSourceID> = []

    /// Whether an offline→online recovery has anything to do: the whole screen failed, or some
    /// servers did. Offline recovery acts on it.
    public var needsOfflineRepair: Bool { isStalled || !failedSourceIDs.isEmpty }

    /// The offline→online repair. A fully failed screen re-`load()`s; a PARTIAL failure repairs only
    /// the dead servers, so the shelves that never stopped working don't flash back to a skeleton.
    func recoverFromOffline() async {
        if isStalled {
            await load()
        } else {
            await reloadFailedFeeds()
        }
    }

    /// Whether a network pass still owes this model a result. False only once `load()` has run to
    /// completion — so it stays true after a cache hydrate (content is on screen, but unverified)
    /// and after a pass the enclosing `.task(id:)` cancelled mid-flight. `AppModel.loadHome()`'s re-entry path
    /// keys on this rather than on `state == .idle`: a cancelled load used to have to blank the
    /// shelves back to `.idle` to be noticed, which with cached content on screen would mean
    /// flashing a skeleton over data the user is already reading.
    var needsNetworkLoad: Bool { !hasLoadedFromNetwork }
    private var hasLoadedFromNetwork = false

    private let feeds: [Feed]
    private let userDataActions: UserDataActions
    /// The stale-while-revalidate cache, hydrated from at launch. Every successful pull is written
    /// back through `serverStore`.
    private let snapshots: SnapshotStore
    private let serverStore: ServerStore
    private var changesTask: Task<Void, Never>?

    /// The sessions this model aggregates, in order. `feeds` is fixed at init, so a change here
    /// means the model is answering for the wrong sessions and must be rebuilt — `AppModel.loadHome()`
    /// compares against it rather than assuming one model lasts the whole session (adding a
    /// second server left the first model in place, so Home stayed single-server until relaunch).
    var sources: [LibrarySource] { feeds.map(\.source) }

    init(feeds: [Feed], userDataActions: UserDataActions, snapshots: SnapshotStore, serverStore: ServerStore) {
        self.feeds = feeds
        self.userDataActions = userDataActions
        self.snapshots = snapshots
        self.serverStore = serverStore
        // Own the iterating Task; cancelled in `isolated deinit` (needed to touch this
        // MainActor-isolated property). Self-notification is expected — this VM's own
        // toggleFavorite also lands here, re-applying the same server data it already set
        // (idempotent).
        changesTask = userDataActions.subscribe { [weak self] change in
            await self?.apply(change)
        }
    }

    isolated deinit {
        changesTask?.cancel()
    }

    /// React to a user-data change from any surface: patch this item wherever it lives (hero,
    /// Continue Watching, Next Up — `mutate` itself no-ops when Home holds none of them), then
    /// — for ANY played-operation change, regardless of whether Home currently holds the
    /// changed item — re-pull the two progress-driven shelves. Played state changes their
    /// membership (a newly-watched item leaves Continue Watching), and a series-level cascade
    /// can move episodes that back a Continue Watching/Next Up entry without the series itself
    /// ever appearing in Home's local state, so the refresh can't be gated on a local match.
    /// A pure favorite change never refetches.
    private func apply(_ change: UserDataActions.Change) async {
        mutate(change.itemID, source: change.source) { $0.withUserData(change.merged(into: $0.userData)) }
        if change.operation == .played {
            await refresh()
        }
    }

    /// Present the last-known feed from disk as loaded content, before a single request goes out.
    /// The network `load()` below then replaces it wholesale — this only decides what the user
    /// looks at while that happens.
    ///
    /// Only commits when the cache actually holds something: an all-empty snapshot would reveal
    /// the "Nothing Here Yet" empty state (nothing focusable on tvOS) over a feed that is about to
    /// arrive, and `load()` reads "content is on screen" to decide whether it may fall back to the
    /// skeleton — so a contentless hydrate must not claim to be one.
    ///
    /// - Returns: whether hydrated content is now on screen. The callers gate the launch reveal on
    ///   it, releasing the launch hold on a cache hit instead of waiting for the network.
    func hydrateFromCache() async -> Bool {
        guard state == .idle else { return false }
        var slices: [FeedSlice] = []
        for feed in feeds {
            guard let snapshot = await snapshots.homeFeed(forServerID: feed.source.sourceID.serverID.rawValue),
                  !snapshot.isEmpty else { continue }
            slices.append(FeedSlice(snapshot, source: feed.source))
        }
        guard !slices.isEmpty else { return false }
        commit(slices)
        state = .loaded
        return true
    }

    /// Supersedes any pass already running: a source change starts a new load without awaiting the
    /// one it cancelled, and that one can land second. A pending refresh is dropped too, since this
    /// pass starts after it was asked for and fetches the progress shelves itself.
    func load() async {
        let pass = beginPass()
        activity = .loading(pass: pass, refreshAfter: false)
        await performLoad(pass)
        guard case .loading(pass, let refreshAfter) = activity else { return }
        activity = .idle
        if refreshAfter, !Task.isCancelled { await refresh() }
    }

    private func beginPass() -> UInt {
        passes &+= 1
        return passes
    }

    private func isCurrent(_ pass: UInt) -> Bool { activity.pass == pass }

    private func performLoad(_ pass: UInt) async {
        // Content already on screen — hydrated from the cache, or a previous pass that landed —
        // stays up through this one: dropping to `.loading` over good stale data is the skeleton
        // flash this whole cache exists to remove. Read before anything mutates the shelves.
        let showsContent = state == .loaded && hasContent
        if !showsContent { state = .loading }
        // Every server's three feeds, fanned out concurrently and merged. Each server's slice
        // fails INDEPENDENTLY: a dead or slow server contributes empty lists instead of taking the
        // whole screen down with it, which is the difference between "one of my servers is
        // unreachable" and "Home is broken". `state` only goes `.failed` when EVERY server failed.
        let results = await withTaskGroup(of: (Int, FeedSlice?).self) { group in
            for (index, feed) in feeds.enumerated() {
                group.addTask { (index, await Self.loadSlice(feed)) }
            }
            var out: [(Int, FeedSlice?)] = []
            for await result in group { out.append(result) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        guard isCurrent(pass) else { return }

        // Cancellation is NOT a server failure. `loadSlice` catches every error, so a cancelled
        // load (the enclosing `.task(id:)` re-firing) arrives here as "every server threw" and
        // would otherwise commit `.failed` — a permanent "couldn't reach your servers" whenever
        // the reload token moves mid-load without the server set changing (a Visible Libraries
        // edit). Back out to `.idle` instead; `AppModel.loadHome()` re-runs `load()` for an unsettled model.
        guard !Task.isCancelled else {
            // Hydrated (or previously loaded) shelves stay up — blanking them here would flash a
            // skeleton over content the user is reading. `hasLoadedFromNetwork` is still false, so
            // `AppModel.loadHome()`'s re-entry path re-runs this pass.
            state = showsContent ? .loaded : .idle
            return
        }

        let slices = results.compactMap { $0 }
        guard !slices.isEmpty else {
            // Nothing came back at all. With no configured feeds that's an empty Home, not a
            // failure; with feeds present it means every one of them threw — but a failed
            // revalidation must never blank content the user is already looking at, so cached
            // shelves stay up and only `failedSourceIDs` records the damage (offline recovery
            // then repairs them per server).
            failedSourceIDs = Set(feeds.map(\.source.sourceID))
            state = feeds.isEmpty || showsContent ? .loaded : .failed("Parallax couldn’t reach your servers.")
            hasLoadedFromNetwork = true
            return
        }
        // A server that failed keeps whatever it currently contributes (its cached slice, or what
        // an earlier pass left) rather than silently vanishing from the shelves — same rule
        // `reloadFailedFeeds` and `refresh` follow. `onScreenSlice` reads pre-commit state, so it
        // has to be resolved before `commit`.
        let merged = zip(feeds, results).map { feed, slice in
            slice ?? (showsContent ? onScreenSlice(for: feed.source.sourceID) : FeedSlice(hero: [], continueWatching: [], nextUp: []))
        }
        commit(merged)
        failedSourceIDs = Set(zip(feeds, results).compactMap { $1 == nil ? $0.source.sourceID : nil })
        if slices.count < feeds.count {
            Log.ui.error("Home: \(self.feeds.count - slices.count) of \(self.feeds.count) server(s) failed; showing the rest")
        }
        state = .loaded
        hasLoadedFromNetwork = true
        await persistSnapshots()
    }

    /// Re-pull ONLY the servers that failed the last `load()`, keeping everything already on
    /// screen. Offline recovery uses it for the PARTIAL-failure case, which `load()` can't
    /// serve: it would drop back to `.loading` and flash the skeleton over content that never
    /// stopped working. Mirrors `FavoritesViewModel.reloadFailedSections`.
    func reloadFailedFeeds() async {
        let failed = feeds.filter { failedSourceIDs.contains($0.source.sourceID) }
        guard !failed.isEmpty else { return }
        let passesBefore = passes
        let repaired = await withTaskGroup(of: (MediaSourceID, FeedSlice?).self) { group in
            for feed in failed {
                // Resolved out here: `sourceID` is a synchronous MainActor-isolated read, so
                // touching it inside the child task is an isolation violation.
                let id = feed.source.sourceID
                group.addTask { (id, await Self.loadSlice(feed)) }
            }
            var out: [MediaSourceID: FeedSlice] = [:]
            for await (id, slice) in group {
                if let slice { out[id] = slice }
            }
            return out
        }
        // A load or refresh that began meanwhile owns the shelves; this repair predates it.
        guard !Task.isCancelled, !repaired.isEmpty, passes == passesBefore else { return }
        // Re-merge in feed order: the repaired slice for a server that came back, and what's
        // already on screen for everyone else — including a server still unreachable, whose
        // cached (or previously loaded) rows must survive a recovery pass that only repaired
        // its siblings. Same carry rule `load()` follows; empty for a server that never
        // contributed anything, which commits as nothing.
        var merged: [FeedSlice] = []
        for feed in feeds {
            let id = feed.source.sourceID
            if let slice = repaired[id] {
                merged.append(slice)
                failedSourceIDs.remove(id)
            } else {
                merged.append(onScreenSlice(for: id))
            }
        }
        commit(merged)
        await persistSnapshots()
    }

    /// Whether the shelves are showing anything at all. Distinguishes "loaded, with content" from
    /// "loaded, genuinely empty" — a failed revalidation may keep the former on screen but must
    /// still be free to report the latter as a failure.
    private var hasContent: Bool {
        !heroFeed.isEmpty || !continueWatching.isEmpty || !nextUp.isEmpty
    }

    /// Write what's on screen back to disk, one file per server that answered. Called after every
    /// pass that commits new shelves (`load`, `reloadFailedFeeds`, `refresh`) so the cache always
    /// mirrors the last screen the user actually saw — including the progress a finished playback
    /// session just moved. Servers in `failedSourceIDs` are skipped: their on-screen slice IS the
    /// cache, so rewriting it is pointless, and their absence must never be persisted as truth.
    ///
    /// An all-empty slice is never written: the launch-story probe (`hasCachedHomeFeed`) is a
    /// file-existence check, so an empty file would skip the story while `hydrateFromCache` —
    /// which rejects empty snapshots — has nothing to put up, leaving the boot uncovered by
    /// story *and* content.
    private func persistSnapshots() async {
        for feed in feeds where !failedSourceIDs.contains(feed.source.sourceID) {
            let slice = onScreenSlice(for: feed.source.sourceID)
            guard !slice.isEmpty else { continue }
            await serverStore.cache(slice.snapshot, for: feed.source.sourceID.serverID)
        }
    }

    /// What this server currently contributes to the shelves — used to carry a healthy server's
    /// items across a merge that only re-fetched some servers.
    private func onScreenSlice(for source: MediaSourceID) -> FeedSlice {
        FeedSlice(
            hero: heroFeed.filter { $0.source.sourceID == source },
            continueWatching: continueWatching.filter { $0.source.sourceID == source },
            nextUp: nextUp.filter { $0.source.sourceID == source }
        )
    }

    /// Re-pull ONLY the progress-driven shelves (Continue Watching + Next Up) without a
    /// full reload — playback moves progress (incl. the new prev/next episode jumps), so
    /// landing back on Home should reflect it. The hero and the current shelves stay on
    /// screen (dimmed) through the round-trip, then the fresh lists crossfade in.
    /// No-op until the first `load()` has landed, and re-entrancy-guarded.
    func refresh() async {
        switch activity {
        case .loading(let pass, _):
            // A `load()` pass owns the shelves while it's in flight — running now could commit
            // fresh progress data only to have the pass's older fan-out overwrite it (and persist
            // the stale result). Queue one re-pull for after the pass instead of dropping it.
            activity = .loading(pass: pass, refreshAfter: true)
            return
        case .refreshing(let pass, _):
            // The in-flight fetch may have started before the change that requested THIS call,
            // so it can land already stale relative to it. Queue one trailing pass; a queue
            // raised during the trailing pass itself queues exactly one more (never unbounded:
            // each pass awaits real network round-trips).
            activity = .refreshing(pass: pass, queued: true)
            return
        case .idle:
            break
        }
        guard state == .loaded else { return }
        let pass = beginPass()
        repeat {
            activity = .refreshing(pass: pass, queued: false)
            let results = await withTaskGroup(of: (Int, ProgressSlice?).self) { group in
                for (index, feed) in feeds.enumerated() {
                    group.addTask { (index, await Self.loadProgressSlice(feed)) }
                }
                var out: [(Int, ProgressSlice?)] = []
                for await result in group { out.append(result) }
                return out.sorted { $0.0 < $1.0 }.map(\.1)
            }
            guard isCurrent(pass) else { return }
            if Task.isCancelled { break }
            let slices = results.compactMap { $0 }
            // Every server failed → keep the stale shelves rather than blanking a working screen.
            guard !slices.isEmpty || feeds.isEmpty else { continue }
            // PARTIAL failure carries the missing server's items forward instead of dropping them:
            // re-merging only the answered servers would silently delete a momentarily-unreachable
            // server's Continue Watching rows from a screen that is otherwise fine — the
            // single-server code this replaced kept its stale shelves for exactly that reason.
            var cw: [[SourcedItem]] = []
            var nu: [[SourcedItem]] = []
            for (feed, slice) in zip(feeds, results) {
                let id = feed.source.sourceID
                cw.append(slice?.continueWatching ?? continueWatching.filter { $0.source.sourceID == id })
                nu.append(slice?.nextUp ?? nextUp.filter { $0.source.sourceID == id })
            }
            continueWatching = .mergedByLastPlayed(cw)
            nextUp = .interleaved(nu)
            await persistSnapshots()
        } while activity == .refreshing(pass: pass, queued: true)
        if isCurrent(pass) { activity = .idle }
    }

    public func toggleFavorite(for itemID: ItemID, source: MediaSourceID) async {
        guard let current = currentItem(itemID, source: source),
              let repo = repo(for: source) else { return }
        let original = current.userData.isFavorite

        mutate(itemID, source: source) { $0.withFavorite(!original) }     // optimistic
        favoriteErrorMessage = nil

        switch await userDataActions.toggleFavorite(
            itemID: itemID,
            source: source,
            currentlyFavorite: original,
            via: repo
        ) {
        case .success(let serverUserData):
            // Merge-scoped like every other patch site: a favorite response's played/position
            // fields are DTO-boundary defaults, not real state — never adopt them wholesale.
            mutate(itemID, source: source) {
                $0.withUserData(UserDataActions.merge(.favorite, payload: serverUserData, into: $0.userData))
            }
        case .skipped:
            mutate(itemID, source: source) { $0.withFavorite(original) }
        case .failure(let error):
            mutate(itemID, source: source) { $0.withFavorite(original) }
            favoriteErrorMessage = error.userMessage
            Log.ui.error("Home toggleFavorite failed: \(error.userMessage) (\(error.networkDiagnostic))")
        }
    }

    // MARK: - Fan-out

    /// One server's full Home contribution.
    private struct FeedSlice {
        let hero: [SourcedHeroEntry]
        let continueWatching: [SourcedItem]
        let nextUp: [SourcedItem]

        var isEmpty: Bool { hero.isEmpty && continueWatching.isEmpty && nextUp.isEmpty }

        /// Re-tag a cached slice with its live source. Snapshots hold the source-agnostic models
        /// only — the tag carries a `Session`, which is never written to disk.
        init(_ snapshot: HomeFeedSnapshot, source: LibrarySource) {
            self.hero = snapshot.hero.map { SourcedHeroEntry(entry: $0, source: source) }
            self.continueWatching = snapshot.continueWatching.map { SourcedItem(item: $0, source: source) }
            self.nextUp = snapshot.nextUp.map { SourcedItem(item: $0, source: source) }
        }

        init(hero: [SourcedHeroEntry], continueWatching: [SourcedItem], nextUp: [SourcedItem]) {
            self.hero = hero
            self.continueWatching = continueWatching
            self.nextUp = nextUp
        }

        var snapshot: HomeFeedSnapshot {
            HomeFeedSnapshot(
                hero: hero.map(\.entry),
                continueWatching: continueWatching.map(\.item),
                nextUp: nextUp.map(\.item)
            )
        }
    }

    /// One server's progress-shelf contribution (the `refresh()` subset).
    private struct ProgressSlice {
        let continueWatching: [SourcedItem]
        let nextUp: [SourcedItem]
    }

    /// nil when this server's feed failed — the caller drops it and keeps the others.
    private static func loadSlice(_ feed: Feed) async -> FeedSlice? {
        do {
            async let heroTask = feed.repo.homeHeroFeed(limit: 12)
            async let cwTask = feed.repo.continueWatching()
            async let nuTask = feed.repo.nextUp()
            let (hero, cw, nu) = try await (heroTask, cwTask, nuTask)
            return FeedSlice(
                hero: hero.map { SourcedHeroEntry(entry: $0, source: feed.source) },
                continueWatching: cw.map { SourcedItem(item: $0, source: feed.source) },
                nextUp: nu.map { SourcedItem(item: $0, source: feed.source) }
            )
        } catch {
            Log.ui.error("Home feed failed for \(feed.source.displayName): \(error.networkDiagnostic)")
            return nil
        }
    }

    private static func loadProgressSlice(_ feed: Feed) async -> ProgressSlice? {
        do {
            async let cwTask = feed.repo.continueWatching()
            async let nuTask = feed.repo.nextUp()
            let (cw, nu) = try await (cwTask, nuTask)
            return ProgressSlice(
                continueWatching: cw.map { SourcedItem(item: $0, source: feed.source) },
                nextUp: nu.map { SourcedItem(item: $0, source: feed.source) }
            )
        } catch {
            Log.ui.error("Home refresh failed for \(feed.source.displayName): \(error.networkDiagnostic)")
            return nil
        }
    }

    private func commit(_ slices: [FeedSlice]) {
        // Continue Watching merges on `lastPlayedDate` — the one key both servers express — so the
        // shelf reads as a single timeline. Hero and Next Up have no comparable cross-server key
        // (hero is a curated recency mix, Next Up is server-ranked), so they interleave round-robin,
        // which keeps every server visible near the front instead of burying the second server
        // behind the whole of the first.
        continueWatching = .mergedByLastPlayed(slices.map(\.continueWatching))
        nextUp = .interleaved(slices.map(\.nextUp))
        heroFeed = .interleaved(slices.map(\.hero))
    }

    private func repo(for source: MediaSourceID) -> LibraryRepository? {
        feeds.first { $0.source.sourceID == source }?.repo
    }

    // MARK: - Local patching

    private func currentItem(_ itemID: ItemID, source: MediaSourceID) -> Item? {
        for entry in heroFeed where entry.source.sourceID == source {
            if entry.entry.presentation.id == itemID { return entry.entry.presentation }
            if entry.entry.playTarget.id == itemID { return entry.entry.playTarget }
        }
        return continueWatching.first { $0.item.id == itemID && $0.source.sourceID == source }?.item
            ?? nextUp.first { $0.item.id == itemID && $0.source.sourceID == source }?.item
    }

    /// Apply `transform` to the matching item wherever it lives (hero, continue-watching,
    /// next-up). It mutates the *current* element rather than re-applying a captured copy,
    /// so a reload that lands mid-toggle keeps its fresh metadata — only the favorite flag
    /// (or the server's `UserItemData`) is swapped. Skips all three rebuilds outright when
    /// Home doesn't currently hold `itemID` anywhere.
    ///
    /// Matches on (source, itemID), never `itemID` alone: Jellyfin derives item GUIDs
    /// deterministically from the media path, so two servers over the same library layout can mint
    /// the SAME id — and even without a collision, a favorite toggled on server A must not repaint
    /// a different server's tile.
    private func mutate(_ itemID: ItemID, source: MediaSourceID, _ transform: (Item) -> Item) {
        guard currentItem(itemID, source: source) != nil else { return }
        heroFeed = heroFeed.map { sourced in
            guard sourced.source.sourceID == source else { return sourced }
            let entry = sourced.entry
            let presentation = entry.presentation.id == itemID ? transform(entry.presentation) : entry.presentation
            let playTarget = entry.playTarget.id == itemID ? transform(entry.playTarget) : entry.playTarget
            guard presentation != entry.presentation || playTarget != entry.playTarget else { return sourced }
            return SourcedHeroEntry(
                entry: HomeHeroFeedEntry(presentation: presentation, playTarget: playTarget, eyebrow: entry.eyebrow),
                source: sourced.source
            )
        }
        continueWatching = continueWatching.map { patched($0, itemID: itemID, source: source, transform) }
        nextUp = nextUp.map { patched($0, itemID: itemID, source: source, transform) }
    }

    private func patched(
        _ sourced: SourcedItem,
        itemID: ItemID,
        source: MediaSourceID,
        _ transform: (Item) -> Item
    ) -> SourcedItem {
        guard sourced.item.id == itemID, sourced.source.sourceID == source else { return sourced }
        return SourcedItem(item: transform(sourced.item), source: sourced.source)
    }
}
