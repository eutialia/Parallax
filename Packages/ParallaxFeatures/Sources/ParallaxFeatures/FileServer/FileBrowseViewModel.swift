import Foundation
import Observation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin

/// Navigation value for one level of a file-server share browse. Drilling into a folder just pushes a new
/// value with the child's path. The lister/`FileSource` is deliberately NOT carried here —
/// neither is `Hashable` — so each level's `FileBrowseViewModel` builds its own from `ref` in
/// `open()`. Rebuilding is cheap: the lister only borrows from the shared connection pool.
public struct FileBrowsePath: Hashable {
    /// The owning server — supplies the host + credentials to build a lister for this level.
    public let ref: FileServerRef
    /// The share being browsed (the server can host many).
    public let share: String
    /// Share-relative path of this level; empty = share root.
    public let path: String

    public init(ref: FileServerRef, share: String, path: String) {
        self.ref = ref
        self.share = share
        self.path = path
    }

    /// The share's own top level, not a folder in it.
    public var isShareRoot: Bool { path.isEmpty }

    /// The level a tap on the folder `name` here opens.
    public func child(named name: String) -> FileBrowsePath {
        FileBrowsePath(ref: ref, share: share, path: path.isEmpty ? name : "\(path)/\(name)")
    }
}

/// Backs one level of `FileBrowseView`: builds the level's lister (`open()`), lists a single
/// directory of a share into sorted subfolders (drill targets) and playable media, warms the
/// thumbnails a viewport ahead, and plays a tapped file. One view model per browsed level — each
/// builds its own lister/`FileSource` (a lister can't ride the `Hashable` nav value). The lister
/// is a thin, stateless borrower of the shared connection pool, so a level owns no connection and
/// has nothing to tear down.
///
/// **Leaving a level does NOT cancel its listing, on purpose.** There is no `deinit` teardown and no
/// `onDisappear` hook: a listing that is cancelled mid-flight leaves a native call the pool cannot
/// reuse the connection under, so the pooled lister CONDEMNS it — parked alive until that call
/// returns, and never handed to another borrower. Cancelling on every back-navigation would
/// therefore burn a warm connection each time. Letting the abandoned load finish instead returns the
/// connection to the pool; it costs one bounded listing (the lister's hard ceiling caps it) plus
/// this model and its `FileSource` staying alive that long. Its writes DO land — and that is the
/// point: coming back to the level finds the listing already there instead of an empty wall,
/// because the view rebuilds against this same model.
///
/// **Leaving a level DOES withdraw its thumbnails.** Prefetch covers only the level on screen:
/// `appear()` holds the level's thumbnail work for as long as the view's `.task` runs, and SwiftUI
/// cancelling that task on a push or pop withdraws whatever is still queued.
///
/// Loading cancels any in-flight task before starting a new one; a stale-guard on the current
/// path ensures a slow, cancelled load can't overwrite the live directory. The level's path is
/// fixed for the model's lifetime, so the guard collapses to the cancellation check — but it's
/// kept explicit so the pattern remains readable. Failures map
/// through `FileSource.mapListError` to the same `AppError` `userMessage` the Jellyfin grid
/// surfaces (`LibraryGridViewModel`), so file-server and Jellyfin errors read in one voice.
@Observable
@MainActor
public final class FileBrowseViewModel {
    /// Whether the level's lister exists yet. Building it reads the Keychain, so it can fail before
    /// anything is listed.
    public enum Setup: Equatable {
        case opening
        case open
        /// `isCredentialLoss`: the saved password's Keychain slot is gone. Terminal — no automatic
        /// retry helps, the user has to supply the password — and the one setup failure that offers
        /// password recovery. Anything else (a transient Keychain read error) stays recoverable.
        case failed(message: String, isCredentialLoss: Bool)
    }

    public let path: FileBrowsePath
    public private(set) var setup = Setup.opening
    public private(set) var folders: [FileEntry] = []
    public private(set) var media: [Item] = []

    /// The level's folders, above its videos.
    public var folderGroup: RowGroup<FileEntry>? { RowGroup(title: "Folders", rows: folders) }
    /// The level's videos, below its folders.
    public var videoGroup: RowGroup<Item>? { RowGroup(title: "Videos", rows: media) }
    /// Strict per-item sidecar-image matches for `media` (keyed by `ItemID`); only matched items
    /// appear. Threaded to each tile so the thumbnail provider prefers a real poster over a frame-grab.
    public private(set) var artwork: [ItemID: FileEntry] = [:]
    /// Why the last listing failed.
    public struct ListingFailure: Equatable {
        public let message: String
        /// The server refused the SIGN-IN (`.auth`, e.g. libsmb2's EPERM for a stale/lost
        /// password) rather than a share/connectivity fault. The failure screen keys on this:
        /// "Share Unavailable — offline or renamed" is a misdiagnosis when the actual fix is
        /// updating the stored credentials.
        public let isSignInRefusal: Bool
        /// The message says what is wrong (`SourceFailure.explainsItself`).
        public let explainsItself: Bool
    }

    /// Where this level's directory listing stands. The listed `folders`/`media` are kept apart
    /// from it: a re-sort or a failure keeps the previous listing on screen.
    public enum Listing: Equatable {
        /// Nothing has been asked for yet, or the lister is being rebuilt.
        case idle
        case loading
        /// A background re-list over content already on screen (stale-while-revalidate). The view
        /// dims via `.staleWhileRevalidate` and never swaps to a skeleton; a failed revalidate
        /// silently returns to `standing`, the failure that was showing before it, if any.
        case revalidating(standing: ListingFailure?)
        case listed
        case failed(ListingFailure)

        var failure: ListingFailure? {
            switch self {
            case .failed(let failure): failure
            case .revalidating(let standing): standing
            case .idle, .loading, .listed: nil
            }
        }
    }

    public private(set) var listing = Listing.idle
    public var isLoading: Bool { listing == .loading }
    public var isRefreshing: Bool { if case .revalidating = listing { true } else { false } }

    /// Whether this level is the one the user is looking at. A level covered by a pushed screen
    /// stays mounted and must not re-list under it, so the view reports its appearance through
    /// `appear()` and `disappear()`.
    private(set) var isOnScreen = false

    /// Showing a blocking failure with nothing listed — a recoverable setup failure, or a
    /// share-root/per-folder listing error — the state an offline→online `recover()` repairs.
    /// Offline recovery acts on it.
    public var isStalled: Bool {
        switch setup {
        case .opening: false
        case .failed(_, let isCredentialLoss): !isCredentialLoss
        case .open: listing.failure != nil && folders.isEmpty && media.isEmpty
        }
    }

    /// The level's ordering. A directory level is small and the share is already connected, so a
    /// change just re-lists this one directory (fast, and picks up any on-disk changes) instead of
    /// caching + re-sorting in memory. The previous listing stays on screen until the new one
    /// arrives (the view only shows a spinner when nothing is loaded yet).
    /// A listing can come back ordered by another sort than the one asked for (a folder with no
    /// created dates), and the level then shows that one without listing again.
    public var sort: BrowseSort {
        get { shownSort }
        set {
            guard newValue != shownSort else { return }
            shownSort = newValue
            listings.choose(newValue, for: path)
            load()
        }
    }
    private var shownSort: BrowseSort

    // Picker lenses over the value-type `sort` (mirrors `LibraryGridViewModel`): views bind to
    // `$model.sortField` / `$model.sortDirection`, each setter writes back through `sort` so its
    // `didSet` reload fires, each getter reads the stored value so `@Observable` tracks it.
    public var sortField: BrowseSort.Field {
        get { sort.field }
        // Adopt the field's natural direction (names A→Z, dates newest-first) rather than carry the
        // previous order, whose label would flip meaning ("Newest" → "Z to A") under a new field.
        set { sort = BrowseSort(field: newValue, direction: newValue.naturalDirection) }
    }
    public var sortDirection: BrowseSort.Direction {
        get { sort.direction }
        set { sort = BrowseSort(field: sort.field, direction: newValue) }
    }

    public var sortMenu: BrowseSortMenu { BrowseSortMenu(browse: sort) }

    private let openShare: (FileServerRef, _ share: String) async throws -> any FileShare
    private let artworkProvider: MediaArtworkProvider
    private let resumeStore: FileResumeStore
    private let playback: PlaybackPresenter
    private let listings: FolderListings
    /// Tells the app this level is live, so foreground refresh and offline recovery can reach it.
    private let onOpen: (FileBrowseViewModel) -> Void
    private var source: FileSource?
    /// Raw directory entries from the latest browse listing, forwarded to playback so sidecar
    /// subtitles match in memory without re-listing the folder over the network.
    private var listedEntries: [FileEntry]?
    private var loadTask: Task<Void, Never>?
    /// The level's one open, kept after it settles so later calls do nothing. `openGeneration`
    /// lets a replaced open tell it is no longer the current one.
    private var openTask: Task<Void, Never>?
    private var openGeneration = 0
    /// Highest media index the viewport-ahead prefetch window has covered; -1 = none yet. Monotonic
    /// per listing so scroll-back re-appearances don't re-hand items to the provider, and reset in
    /// the same main-actor turn a fresh listing lands, so no re-materialized cell's onAppear can
    /// read the dead order's watermark.
    private var prefetchedThrough = -1
    /// Where `prefetchWindow` sends a window. With no appearance holding the level, windows wait in
    /// a buffer, so one asked for before `appear` takes over (a tile materialising on the pop back,
    /// ahead of the view's `.task`) still lands. Each appearance owns its own stream, tagged with its
    /// epoch, so one still winding down after a newer one started never touches the newer one's state.
    private var prefetchSink = PrefetchSink.buffering([])
    private var appearances = 0
    /// Monotonic token so only the LATEST listing flight may move `listing`. A re-sort or
    /// foreground revalidate cancels the prior task, which still resumes to unwind — and would
    /// otherwise settle `listing` while the new flight is in progress. The data writes are already stale-guarded by
    /// `Task.isCancelled`; this guards the phase. `load` and `refresh` share one counter and one
    /// `loadTask` (single-flight): whichever starts last owns the generation. Only `load` preempts;
    /// `refresh` skips while either is in flight.
    private var loadGeneration = 0
    /// A refresh's start and end, in the retained log.
    private let lifecycle: DiagnosticsChannel
    private let clock: any Clock<Duration>

    init(
        path: FileBrowsePath,
        openShare: @escaping (FileServerRef, _ share: String) async throws -> any FileShare,
        artworkProvider: MediaArtworkProvider,
        resumeStore: FileResumeStore,
        playback: PlaybackPresenter,
        listings: FolderListings,
        lifecycle: DiagnosticsChannel,
        clock: any Clock<Duration>,
        onOpen: @escaping (FileBrowseViewModel) -> Void
    ) {
        self.lifecycle = lifecycle
        self.clock = clock
        self.path = path
        self.openShare = openShare
        self.artworkProvider = artworkProvider
        self.resumeStore = resumeStore
        self.playback = playback
        self.listings = listings
        self.shownSort = listings.sort(of: path)
        self.onOpen = onOpen
    }

    /// What the view's `.task` runs each time the level appears: marks it as the one on screen, opens
    /// it if it isn't open yet, then runs its thumbnail prefetch until the task is cancelled — the
    /// level leaving the screen, pushed past or popped. The cancellation withdraws every thumbnail
    /// the level still waits on. An open that was cancelled before it built the lister left the
    /// level `.opening`, so the next appearance picks it up again.
    public func appear() async {
        isOnScreen = true
        await open()
        guard !Task.isCancelled else { return }
        appearances += 1
        let epoch = appearances
        let (windows, sink) = AsyncStream<PrefetchWindow>.makeStream()
        switch prefetchSink {
        case .buffering(let buffered):
            buffered.forEach { sink.yield($0) }
        case .appearance:
            // The previous appearance is still winding down and withdraws what it was handed.
            prefetchedThrough = -1
        }
        prefetchSink = .appearance(epoch, sink)
        let (artworkProvider, ref) = (artworkProvider, path.ref)
        await withDiscardingTaskGroup { group in
            for await window in windows {
                group.addTask { await artworkProvider.prefetch(window.items, ref: ref, sidecars: window.sidecars) }
            }
        }
        guard case .appearance(epoch, _) = prefetchSink else { return }
        prefetchSink = .buffering([])
        prefetchedThrough = -1
    }

    /// The level left the screen: pushed past, popped, or covered.
    public func disappear() {
        isOnScreen = false
    }

    /// Builds this level's lister and starts the first list. Failure before the lister exists lands
    /// in `setup`; only a confirmed-lost credential slot is terminal. There is one open at a time:
    /// callers join the one in flight, and once it has settled this does nothing. A cancelled open
    /// changes nothing and is forgotten, so the level stays reopenable; cancelling the caller
    /// cancels the open.
    public func open() async {
        onOpen(self)
        let task = openTask ?? startOpen()
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func startOpen() -> Task<Void, Never> {
        openGeneration += 1
        let generation = openGeneration
        let task = Task { await self.buildSource(generation: generation) }
        openTask = task
        return task
    }

    private func buildSource(generation: Int) async {
        func abandon() {
            if openGeneration == generation { openTask = nil }
        }
        do {
            let share = try await openShare(path.ref, path.share)
            // The factory awaits a Keychain read, so this level may already have been popped, or
            // the open replaced after a password change, by the time it returns.
            guard !Task.isCancelled else { return abandon() }
            source = FileSource(share: share)
            setup = .open
            load()
        } catch {
            guard !Task.isCancelled else { return abandon() }
            let appError = error as? AppError ?? .unexpected("File share open", underlying: AnySendableError(error))
            let isCredentialLoss = if case .auth(.credentialUnavailable) = appError { true } else { false }
            setup = .failed(message: appError.userMessage, isCredentialLoss: isCredentialLoss)
        }
    }

    /// The offline→online repair for a stalled level: re-list it, or rebuild it when the lister
    /// never got built. An open still in flight is joined, not restarted.
    public func recover() async {
        guard source != nil else {
            if case .failed = setup {
                setup = .opening
                openTask = nil
            }
            await open()
            return
        }
        load()
    }

    /// After a new password verified and was stored: rebuild the lister. Deliberately NOT `load()`
    /// — the current lister was built with the OLD password (it's baked into the credentials the
    /// pool keys connections by), so re-listing through it would just be refused again. An open
    /// still in flight holds the old password, so it is cancelled and replaced.
    public func reopenAfterPasswordRecovery() async {
        openTask?.cancel()
        openTask = nil
        loadTask?.cancel()
        loadGeneration += 1
        source = nil
        folders = []
        media = []
        artwork = [:]
        listedEntries = nil
        listing = .idle
        setup = .opening
        await open()
    }

    /// Moves on each time a player session ends, so every tile on screen reads its picture and
    /// progress again: the session may have moved both.
    public private(set) var tileRevision = 0

    /// A video's tile: its own thumbnail, generated on a miss, or the picture where it was
    /// stopped; and how far it has been watched.
    public func tile(for item: Item) async -> FileTile {
        let ref = path.ref
        let sidecar = artwork[item.id]
        let own = await artworkProvider.artwork(for: item, ref: ref, sidecar: sidecar)
        // After the thumbnail, which waits out a playback while generation is held.
        let progress = await resumeStore.progress(for: FileResumeKey(server: ref.id, item: item.id))
        let resumeFrame: ArtworkSource? = if let position = progress?.resumePosition {
            await artworkProvider.resumeFrame(of: item, ref: ref, sidecar: sidecar, at: position)
        } else {
            nil
        }
        return FileTile(item: item, artwork: own, resumeFrame: resumeFrame, progress: progress)
    }

    func playbackEnded() {
        tileRevision += 1
    }

    /// Plays a browsed file through the app's one player.
    public func play(_ item: Item) {
        playback.playFile(item, ref: path.ref, directoryEntries: listedEntries)
    }

    /// Viewport-ahead prefetch: when the media tile at `index` materialises, hands the level's
    /// prefetch the tile's own item and the next `lookahead` items, all those past the current
    /// watermark. Monotonic, so each item is handed over once per listing and appearance; the
    /// provider dedupes any overlap (cache / pending / negative-cache) anyway. A tile below the
    /// watermark was already claimed by the level, so scrolling it off withdraws only its visible
    /// priority: its thumbnail still finishes while the level is on screen, unless the bounded
    /// prefetch backlog evicts it first.
    public func prefetchWindow(from index: Int, lookahead: Int) {
        let upper = min(index + lookahead, media.count - 1)
        let lower = max(prefetchedThrough + 1, index)
        guard lower <= upper else { return }
        prefetchedThrough = upper
        let window = PrefetchWindow(items: Array(media[lower...upper]), sidecars: artwork)
        switch prefetchSink {
        case .buffering(let buffered):
            prefetchSink = .buffering(buffered + [window])
        case .appearance(_, let sink):
            // The appearance was cancelled but has not wound down yet: the window belongs to the next.
            guard case .terminated = sink.yield(window) else { return }
            prefetchSink = .buffering([])
            prefetchedThrough = -1
            prefetchWindow(from: index, lookahead: lookahead)
        }
    }

    public func load() {
        guard let source else { return }
        // A foreground revalidate may still be in flight; this load owns the single flight now.
        listing = .loading
        loadTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        loadTask = Task { [source, share = path.share, path = path.path, sort] in
            do {
                let fresh = try await source.browse(in: path, sort: sort)
                guard generation == loadGeneration, !Task.isCancelled else { return }
                show(fresh)
                listing = .listed
            } catch {
                guard generation == loadGeneration, !Task.isCancelled else { return }
                let appError = FileSource.mapListError(error, share: share, path: path)
                let isSignInRefusal = if case .auth = appError { true } else { false }
                let explainsItself = if case .source(let failure) = appError { failure.explainsItself } else { false }
                listing = .failed(ListingFailure(
                    message: appError.userMessage, isSignInRefusal: isSignInRefusal, explainsItself: explainsItself))
            }
        }
    }

    /// Stale-while-revalidate re-list of this level. The in-flight/empty/stalled split matters
    /// because offline recovery ALSO fires `load()` on the same `.active` edge whenever
    /// `isStalled` (errored, nothing listed): falling through to `load()` here too would race it
    /// and list the folder twice. So:
    /// - A listing ALREADY IN FLIGHT does NOTHING. It is about to deliver fresh data, which is all
    ///   a revalidate wants; preempting it just cancels a live listing.
    ///   This is also what keeps the offline-recovery race honest: `load()` moves `listing` to
    ///   `.loading` synchronously, so by the time this runs (after the foreground flush suspension) `isStalled`
    ///   already reads false and the stalled guard below would wave the second flight through.
    /// - Empty AND no error (a healthy empty folder) falls through to `load()` — there is nothing
    ///   to preserve, and nobody else owns re-listing this case.
    /// - Empty WITH an error (a stalled level) does NOTHING — offline recovery owns it.
    /// - Otherwise (content on screen) revalidates in place: keeps folders/media/artwork up the
    ///   whole time and never paints an error over content the user is already browsing. A failed
    ///   revalidate is a silent no-op.
    public func refresh() {
        guard let source, !isLoading, !isRefreshing else { return }
        guard !isStalled else { return }
        if folders.isEmpty && media.isEmpty {
            load()
            return
        }
        let standing = listing.failure
        listing = .revalidating(standing: standing)
        loadTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        // The CLOSING mark is made from inside the task, not around the call. `refresh()` returns the
        // instant it has spawned this, so a bracket at the call site would measure the spawn (~1ms)
        // and say nothing about the work. What matters is when the listing FINISHES, so the start
        // instant is captured here at spawn and the elapsed time is reported from the task's `defer`.
        let elapsed = clock.stopwatch()
        let lifecycle = lifecycle
        let (share, path) = (path.share, path.path)
        lifecycle.mark("→ refresh \(share)\(DiagnosticsRedaction.path(path))")
        loadTask = Task { [source, sort] in
            defer {
                lifecycle.mark(
                    "← refresh \(share)\(DiagnosticsRedaction.path(path)) in \(elapsed())")
            }
            let fresh = try? await source.browse(in: path, sort: sort)
            guard generation == loadGeneration else { return }
            if let fresh, !Task.isCancelled {
                show(fresh)
                // A stale error must not repaint over a refresh that came back healthy — an empty
                // listing here means "Nothing Here", not the old failure.
                listing = .listed
            } else {
                // Failed background revalidate must not paint over content the user is browsing —
                // folders/media/artwork and the standing failure stay exactly as they were.
                listing = standing.map(Listing.failed) ?? .listed
            }
        }
    }

    private func show(_ listing: BrowseListing) {
        folders = listing.folders
        media = listing.media
        artwork = listing.artwork
        listedEntries = listing.entries
        shownSort = listing.sort
        prefetchedThrough = -1
    }
}

/// Items a level hands its thumbnail prefetch, with the sidecar matches from the same listing.
private struct PrefetchWindow: Sendable {
    let items: [Item]
    let sidecars: [ItemID: FileEntry]
}

/// A buffer while no appearance holds the level, or the stream of the appearance that does.
private enum PrefetchSink {
    case buffering([PrefetchWindow])
    case appearance(Int, AsyncStream<PrefetchWindow>.Continuation)
}
