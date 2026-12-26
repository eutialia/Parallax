import Foundation
import Observation
import os
import ParallaxCore
import ParallaxJellyfin

@Observable
@MainActor
public final class SeriesDetailViewModel {
    private enum LoadState {
        case loading, loaded(SeriesDetail, [Season]), failed(String)
    }

    private var state: LoadState = .loading
    public var phase: DetailPhase {
        switch state {
        case .loading: .loading
        case .loaded(let detail, _): .loaded(DetailHeader(series: detail.series))
        case .failed(let message): .failed(title: "Couldn’t Load This Series", message: message)
        }
    }
    private(set) var episodesBySeasonID: [ItemID: [Episode]] = [:]

    /// Showing the blocking full-screen failure — the state an offline→online recovery should
    /// re-`load()`. Offline recovery acts on it.
    public var isStalled: Bool { if case .failed = state { true } else { false } }
    public private(set) var episodesLoading = false
    /// True once `load()` has RETURNED — successfully, failed, or with an empty series — unless it
    /// was cancelled. Not
    /// `!episodesLoading`, which is also true before the fetch starts. It's the only thing that
    /// separates "the episodes haven't arrived" from "there are none" for the hero's play pill
    /// (`SeriesPlayAction.Availability`), so it must be set on every exit path.
    public private(set) var episodesSettled = false
    public private(set) var isFavorite = false
    public var favoriteToggle: ItemToggle { .favorite(isFavorite) }
    public private(set) var resumeEpisode: Episode?
    /// Drives the stale-while-revalidate dim during `refresh()` (re-pull after a
    /// playback session ends). Also a re-entrancy guard — see `refreshQueued` below for what
    /// happens to a `refresh()` call that arrives while this is true.
    public private(set) var isRefreshing = false
    /// Set when `refresh()` is called while one is already in flight. The in-flight run may
    /// have already read stale data by the time the caller's change landed, so rather than
    /// dropping the request, `refresh()` re-runs itself once more after the current pass
    /// completes.
    private var refreshQueued = false
    /// True while a favorite toggle is round-tripping — mirrors `MovieDetailViewModel`'s
    /// `playedInFlight` exactly: the service's own per-`(itemID, .favorite)` guard coalesces
    /// the NETWORK write, but not this VM's local optimistic flip, so this guards
    /// `toggleFavorite`'s re-entrancy and gates `isFavorite` in `apply(_:)` the same way.
    private var favoriteInFlight = false

    private let repo: LibraryRepository
    private let session: Session
    /// Which server this series lives on — see `MovieDetailViewModel.source`.
    private let source: MediaSourceID
    private let itemID: ItemID
    private let userDataActions: UserDataActions
    private let playback: PlaybackPresenter
    private var changesTask: Task<Void, Never>?

    init(repo: LibraryRepository, itemID: ItemID, session: Session, userDataActions: UserDataActions, playback: PlaybackPresenter) {
        self.repo = repo
        self.session = session
        self.source = .jellyfin(session.id)
        self.itemID = itemID
        self.userDataActions = userDataActions
        self.playback = playback
        // Own the iterating Task; cancelled in deinit.
        changesTask = userDataActions.subscribe { [weak self] change in
            await self?.apply(change)
        }
    }

    isolated deinit {
        changesTask?.cancel()
    }

    /// React to a user-data change from any surface. A change on THIS series patches the
    /// loaded detail and, when it's a played change, refetches the episode shelves + resume
    /// target — series cascade contract: marking a series played moves every episode
    /// server-side but the event still carries only the series' own itemID/UserItemData (no
    /// per-episode fan-out), so refetching is the only way to learn which episodes moved.
    /// Keying on `operation == .played` (rather than diffing a locally-cached flag) skips a
    /// needless re-pull on a pure favorite toggle. A played change for one of THIS series'
    /// OWN episodes (matched against `episodesBySeasonID` — this VM holds that list) patches
    /// the episode in place for the immediate badge, then ALSO refetches: marking an episode
    /// watched from its own shelf can move `resumeEpisode` to a different episode (or clear
    /// it), and the event carries only that one episode's data, never the new Next Up target.
    /// A played change matching `resumeEpisode` directly (not via the shelf loop — e.g. marked
    /// watched from the hero) refetches for the same reason. A favorite change on one of our
    /// episodes, or any change for an episode of a DIFFERENT series, stays a plain in-place
    /// patch (or no-op, if the itemID matches nothing we hold). Every patch below goes through
    /// `change.merged(into:)`, not the raw payload: a played-operation response's favorite
    /// field (or a favorite response's played/position fields) is a DTO-boundary default, not
    /// real state, and adopting it wholesale would flip the field the OTHER operation owns.
    /// `isFavorite` skips the patch while `favoriteInFlight` — the same no-clobber rule
    /// `MovieDetailViewModel` follows — so a differently-sourced broadcast landing mid-toggle
    /// can't revert the optimistic value. Stays on `.loaded` throughout — `refresh()` already
    /// never re-skeletons. All matches only set `needsRefresh`; the actual `await refresh()`
    /// runs once at the end, never twice in one `apply`.
    private func apply(_ change: UserDataActions.Change) async {
        // Single-server screen: ignore other servers' changes outright (see MovieDetailViewModel).
        guard change.source == source else { return }
        guard case .loaded(let detail, let seasons) = state else { return }

        // Single deferred refresh point: every match below only sets `needsRefresh`, and the
        // one `await refresh()` at the end runs at most once per `apply` regardless of which
        // branch (or several) matched.
        var needsRefresh = false

        if detail.series.id == change.itemID {
            let merged = change.merged(into: detail.series.userData)
            state = .loaded(detail.withSeries(detail.series.withUserData(merged)), seasons)
            if !favoriteInFlight { isFavorite = merged.isFavorite }
            needsRefresh = change.operation == .played
        } else {
            if let resumeEpisode, resumeEpisode.id == change.itemID {
                self.resumeEpisode = resumeEpisode.withUserData(change.merged(into: resumeEpisode.userData))
                // A played change landing directly on the current Resume target (e.g. marked
                // watched from the hero, not from its own shelf row) can move `resumeEpisode`
                // to a different episode — this in-place patch alone can't discover that, so
                // it needs the same refetch the shelf-row match below triggers.
                if change.operation == .played { needsRefresh = true }
            }
            // Iterate a snapshot-safe COW pattern: `break` right after the one possible match
            // (episode IDs are unique) rather than continuing to walk `episodesBySeasonID`
            // after writing back into it — the in-loop subscript write below triggers a
            // copy-on-write, so continuing past it would iterate a copy that's already stale
            // relative to what `episodesBySeasonID` now holds.
            episodeLoop: for (seasonID, episodes) in episodesBySeasonID {
                guard let idx = episodes.firstIndex(where: { $0.id == change.itemID }) else { continue }
                episodesBySeasonID[seasonID]?[idx] = episodes[idx].withUserData(change.merged(into: episodes[idx].userData))
                if change.operation == .played { needsRefresh = true }
                break episodeLoop
            }
        }

        if needsRefresh {
            await refresh()
        }
    }

    /// The page came on screen, for the first time or again. Loads it unless it has settled: leaving
    /// the page cancels its load, episodes included.
    public func appeared() async {
        guard !episodesSettled else { return }
        await load()
    }

    func load() async {
        // A page whose header is up keeps it while the rest is asked for again.
        if case .loaded = state {} else { state = .loading }
        // Cleared for THIS run (an offline recovery re-loads) and set on the way out of every
        // branch below — including the two failures, which are exactly when the pill has to
        // stop claiming the episodes are still coming. A load cut short by leaving the page has
        // settled nothing.
        episodesSettled = false
        episodesLoading = true
        defer {
            episodesLoading = false
            episodesSettled = !Task.isCancelled
        }
        do {
            async let detailTask = repo.detail(for: itemID)
            async let seasonsTask = repo.seasons(of: itemID)
            // Resume runs in parallel from the top — it's an independent /Shows/NextUp
            // call, so it must NOT serialize ahead of the episode-list fetch below
            // (that delayed the episodes by a full extra round-trip).
            async let resumeTask = repo.resumeEpisode(forSeries: itemID)
            let (detail, seasons) = try await (detailTask, seasonsTask)
            guard case .series(let sd) = detail else {
                state = .failed("Your server returned something that isn’t a series.")
                return
            }
            state = .loaded(sd, seasons)
            isFavorite = sd.series.userData.isFavorite
            if !seasons.isEmpty {
                await loadEpisodes(for: seasons)
            }
            // resumeTask already ran concurrently; awaiting it here adds no latency.
            do {
                resumeEpisode = try await resumeTask
            } catch {
                Log.ui.error("SeriesDetail resume load failed: \(error.networkDiagnostic)")
                // The episodes know how far the series is watched too.
                resumeEpisode = episodesInOrder.first { $0.userData.isInProgress } ?? episodesInOrder.first { !$0.userData.played }
            }
        } catch is CancellationError {
            // The page was left; `appeared()` loads it when it is back.
        } catch let error as AppError {
            Log.ui.error("SeriesDetail load failed: \(error.userMessage)")
            state = .failed(error.userMessage)
        } catch {
            Log.ui.error("SeriesDetail load unexpected: \(String(describing: type(of: error)))")
            state = .failed("Something went wrong. Go back and open it again.")
        }
    }

    /// Re-pull the progress-driven data after a playback session ends so the season
    /// shelves' progress bars / watched checks and the hero's Resume target reflect the
    /// position the player just moved. Stays on `.loaded` and — crucially — does NOT set
    /// `episodesLoading`, so the shelves never flash their skeleton; the `staleWhileRevalidate`
    /// dim covers the swap instead. Both fields land in one `@Observable` transaction (no
    /// `await` between the assignments and the `defer`'d flag clear) so the dim lifts on fully
    /// fresh data. Whatever the server doesn't answer keeps what the page already shows.
    ///
    /// Only the episode-level state moves when an episode finishes, so refresh re-pulls just
    /// the episodes and the next-up Resume target. The series detail (overview, seasons) and
    /// `isFavorite` are untouched by playback, so it skips the `detail` re-pull entirely —
    /// fewer round-trips, and no race against an in-flight favorite toggle.
    public func refresh() async {
        guard case .loaded(_, let seasons) = state else { return }
        // A refresh requested while one is already in flight can't just drop through: the
        // in-flight fetch may have started before the change that requested THIS call, so it
        // can land already stale relative to it. Queue one trailing pass instead of dropping
        // it — `refreshQueued` is re-checked after every pass, so a queue raised during the
        // trailing pass itself queues exactly one more (never unbounded: each pass awaits
        // real network round-trips).
        guard !isRefreshing else {
            refreshQueued = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshQueued = false
            async let resumeTask = repo.resumeEpisode(forSeries: itemID)
            let refreshedEpisodes = await fetchEpisodes(for: seasons)
            var refreshedResume = resumeEpisode
            do {
                refreshedResume = try await resumeTask
            } catch {
                Log.ui.error("SeriesDetail resume refresh failed: \(String(describing: type(of: error)))")
            }
            episodesBySeasonID.merge(refreshedEpisodes) { _, refreshed in refreshed }
            resumeEpisode = refreshedResume
        } while refreshQueued
    }

    public func episodes(for seasonID: ItemID) -> [Episode] {
        episodesBySeasonID[seasonID] ?? []
    }

    /// The seasons that get a shelf: a season the server lists with no episodes in it has nothing
    /// to show.
    public var populatedSeasons: [Season] {
        guard case .loaded(_, let seasons) = state else { return [] }
        return Self.shelfOrder(seasons.filter { !episodes(for: $0.id).isEmpty })
    }

    /// The server's order with Specials (season 0) moved to the end: the story's first season
    /// opens the page, and extras follow it.
    nonisolated static func shelfOrder(_ seasons: [Season]) -> [Season] {
        seasons.filter { $0.indexNumber != 0 } + seasons.filter { $0.indexNumber == 0 }
    }

    /// A season shelf's episode tile: the numbered title under the still, a check once watched,
    /// the progress bar while under way, and the time left or the running time.
    public nonisolated struct EpisodeTile: Equatable, Sendable {
        public let title: String
        /// The check only: the bar on the art already carries partial progress, so a ring would
        /// say it twice.
        public let badge: WatchedBadge
        public let progress: Double?
        public let caption: String?

        /// What the tile reads: the episode and its time under the art, and only the bar on it.
        public var text: TileText { .underArt(title, leading: caption, trailing: nil, progress: progress) }

        init(_ episode: Episode) {
            title = episode.indexedNameCaption
            badge = episode.userData.played ? .watched : .none
            progress = episode.shelfPlaybackProgress
            caption = episode.timeCaption()
        }

        private init(title: String, badge: WatchedBadge, progress: Double?, caption: String?) {
            (self.title, self.badge, self.progress, self.caption) = (title, badge, progress, caption)
        }

        /// The card of the episode now playing: its time reads after "Playing".
        func playing() -> EpisodeTile {
            EpisodeTile(title: title, badge: badge, progress: progress, caption: TileText.playingLine(caption))
        }
    }

    public func tile(for episode: Episode) -> EpisodeTile {
        EpisodeTile(episode)
    }

    /// First playable episode — S1 E1 in the common case, skipping Specials
    /// (season 0) whenever a regular season exists. This is the "Play" target
    /// that survives a fully-watched series: Jellyfin's /Shows/NextUp returns
    /// nothing once everything is played (and treats an empty series as
    /// watched), which used to take the Play button down with it.
    public var firstEpisode: Episode? { episodesInOrder.first }

    /// The episodes from the first regular season on, or the Specials of a series with no other.
    private var episodesInOrder: [Episode] {
        guard case .loaded(_, let seasons) = state else { return [] }
        let ordered = seasons.sorted { ($0.indexNumber ?? Int.max) < ($1.indexNumber ?? Int.max) }
        let regular = ordered.filter { ($0.indexNumber ?? 0) > 0 }
        return (regular.isEmpty ? ordered : regular).flatMap { episodes(for: $0.id) }
    }

    /// The overview and ledger above the season shelves, or nil when the series has nothing to put there.
    public var info: DetailInfo? {
        guard case .loaded(let sd, _) = state else { return nil }
        let info = DetailInfo(series: sd)
        return info.hasContent ? info : nil
    }

    /// The hero's play pill. Built from the resume target, the first episode and whether the
    /// episodes have settled — see `SeriesPlayAction`.
    public var playAction: SeriesPlayAction {
        SeriesPlayAction.resolve(resume: resumeEpisode, first: firstEpisode, episodesSettled: episodesSettled)
    }

    /// The play pill's width reserve. Known from the seasons the moment the page loads, before the
    /// resume target, so the pill takes its final width once and keeps it.
    public var playReserveTitle: String {
        let seasons: [Season] = if case .loaded(_, let seasons) = state { seasons } else { [] }
        let episodes = episodesBySeasonID.values.flatMap(\.self) + [resumeEpisode].compactMap(\.self)
        return ItemPlayButtonLabel.episodeReserveTitle(
            seasons: seasons.compactMap(\.indexNumber) + episodes.compactMap(\.parentIndexNumber),
            episodes: seasons.compactMap(\.episodeCount) + episodes.compactMap(\.indexNumber)
        )
    }

    /// Starts the hero's play target. A no-op while there is none — the pill stays focusable then.
    public func play() {
        guard let target = playAction.target else { return }
        playback.play(target, in: session)
    }

    /// Starts one episode from a season shelf.
    public func play(_ episode: Episode) {
        playback.play(episode, in: session)
    }

    public func toggleFavorite() async {
        // The service's in-flight guard coalesces the NETWORK write only — it never sees this
        // VM's local optimistic flip. Without this early-return, a rapid double-tap would flip
        // `isFavorite` back to `original` for a frame before the first call's `.skipped` outcome
        // re-settles it, a visible flicker.
        guard !favoriteInFlight else { return }
        let original = isFavorite
        favoriteInFlight = true
        defer { favoriteInFlight = false }
        isFavorite = !original
        switch await userDataActions.toggleFavorite(itemID: itemID, source: source, currentlyFavorite: original, via: repo) {
        case .success(let server):
            isFavorite = server.isFavorite
        case .skipped:
            isFavorite = original
        case .failure(let error):
            isFavorite = original
            Log.ui.error("series toggleFavorite failed: \(error.userMessage) (\(error.networkDiagnostic))")
        }
    }

    private func loadEpisodes(for seasons: [Season]) async {
        episodesBySeasonID = await fetchEpisodes(for: seasons)
        episodesLoading = false
    }

    /// Concurrently fetch every season's episodes; a season that fails is absent from the result.
    /// Pure fetch — no state side effects — so `load()` (with the `episodesLoading` skeleton) and
    /// `refresh()` (dimmed, no skeleton) share it.
    private func fetchEpisodes(for seasons: [Season]) async -> [ItemID: [Episode]] {
        var bySeason: [ItemID: [Episode]] = [:]
        await withTaskGroup(of: (ItemID, [Episode])?.self) { group in
            for season in seasons {
                let seasonID = season.id
                group.addTask {
                    do {
                        let episodes = try await self.repo.episodes(of: seasonID)
                        return (seasonID, episodes)
                    } catch {
                        Log.ui.error("Season episodes load failed: \(String(describing: type(of: error)))")
                        return nil
                    }
                }
            }
            for await case let (seasonID, episodes)? in group {
                bySeason[seasonID] = episodes
            }
        }
        return bySeason
    }
}
