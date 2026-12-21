import SwiftUI
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxFeatures

extension View {
    /// The single `FileBrowsePath` navigation-destination registration for a stack: drilling into a
    /// folder pushes a child `FileBrowsePath`, and this one declaration resolves it no matter how
    /// many levels deep the push happens. Apply it ONCE, wrapping the share-root `FileBrowseView` —
    /// never inside `FileBrowseView` itself (see the comment on its `body`) or a second registration
    /// lands on the stack as soon as a folder is one level deep. Every PUSHED level drops the tab
    /// sidebar (`tvHidesTabSidebar()`); the root keeps it, since this call's own site is the root.
    func fileBrowseDestination() -> some View {
        navigationDestination(for: FileBrowsePath.self) { FileBrowseView(path: $0).tvHidesTabSidebar() }
    }
}

/// `FileBrowseView.body`'s branch discriminator — see `crossfadeStateSwap`.
private enum FileBrowseContentPhase: Hashable {
    case wall
    case status
}

/// One level of a file-server share's folder browse: a grid of subfolders (drill in) above the level's
/// playable media (play). Folders push a child `FileBrowsePath` (the destination recurses back into
/// this same view); media plays through the app's `PlaybackPresenter`, the same entry point the
/// library grid's file-server tiles use (`playback.playFile(_:ref:)`).
///
/// Connections belong to the shared pool, not to a level: the level's `FileBrowseViewModel` opens
/// from `.task`, and its `open()` builds a lister and lists `path.path`. Every level of every
/// share borrows the same warm connections, so a drill-in costs no handshake and leaving a level
/// tears nothing down — the pool ages idle connections out on its own, and only ever while nobody is
/// using them. It deliberately KEEPS one warm connection per share indefinitely (not a leak: that
/// survivor is what makes the next drill-in handshake-free — see `SMBConnectionPool.reapIdle`).
struct FileBrowseView: View {
    let path: FileBrowsePath

    @Environment(AppModel.self) private var app

    var body: some View {
        FileBrowseLevelView(app: app, path: path)
    }
}

private struct FileBrowseLevelView: View {
    let app: AppModel
    let path: FileBrowsePath

    @Environment(\.appIdiom) private var idiom
    @Environment(\.prefersReducedResourceUsage) private var prefersReducedResourceUsage
    @State private var model: FileBrowseViewModel
    /// Drives the pushed password-recovery form. One level at a time can be in a failure state, so
    /// only one level's binding is ever live.
    @State private var isEnteringPassword = false

    init(app: AppModel, path: FileBrowsePath) {
        self.app = app
        self.path = path
        _model = State(initialValue: app.makeFileBrowse(path))
    }

    var body: some View {
        Group {
            switch model.screen {
            case .loading, .wall:
                listedLevel
            case .cantOpen(let notice), .shareUnavailable(let notice):
                status(notice, systemImage: "externaldrive.badge.xmark")
            case .signInRefused(let notice):
                status(notice, systemImage: "key.slash")
            case .folderFailed(let notice):
                status(notice, systemImage: "exclamationmark.triangle")
            case .empty(let notice):
                status(notice, systemImage: "folder")
            }
        }
        .crossfadeStateSwap(contentPhase)
        // tvOS deliberately carries NO in-content title, matching `LibraryGridView` (a tvOS
        // navigation title renders as in-content text that clips against the grid when the wall
        // scrolls). At the share ROOT the collapsed sidebar's pill names the surface; pushed folder
        // levels run unlabeled — `tvHidesTabSidebar()` drops that pill with the rest of the tab
        // chrome, a known trade against the broken-sidebar-over-push bug it exists to avoid. iOS
        // keeps the bar title (the current folder name) for drill-down orientation.
        #if !os(tvOS)
        .mediaWallTitle(model.title, idiom: idiom)
        #endif
        // Recursion: drilling into a folder pushes a child `FileBrowsePath`, which lands back here a
        // level deeper. NOT registered here — a `navigationDestination(for:)` only needs declaring
        // ONCE per `NavigationStack`, at any ancestor of the pushes; a deeper push still resolves
        // through that single ancestor declaration. Redeclaring it on every level (as this used to)
        // put a second `FileBrowsePath` registration on the stack the moment a folder was one level
        // deep, which is exactly SwiftUI's "A navigationDestination... was declared earlier on the
        // stack" warning. The one declaration lives where the share root is first pushed —
        // `fileBrowseDestination()` below, applied at `libraryEntryDestination(for:)`'s `.fileServer` case.
        #if !os(tvOS)
        // iPhone/iPad carry the sort control in the nav bar's trailing edge. (tvOS instead rides it
        // in-content above the grid — toolbar items can't join the tvOS focus engine; see
        // `FileBrowseSortHeader`.) Mounted unconditionally so it doesn't blink in after the push
        // settles.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                FileBrowseToolbarSortButton(model: model)
            }
        }
        #endif
        .screenFloor()
        // In-place credential recovery, from both password-shaped dead ends on this screen (the
        // lost Keychain slot before the lister exists, and the server refusing the sign-in at the
        // share root). Pushed, not modal — it's a task within this browse, and the same idiom the
        // settings share list uses for the identical repair.
        .navigationDestination(isPresented: $isEnteringPassword) {
            FilePasswordRecoveryView(app: app, id: path.ref.id, data: path.ref.data) {
                isEnteringPassword = false
                Task { await model.reopenAfterPasswordRecovery() }
            }
            .tvHidesTabSidebar()
        }
        // Lifecycle: on back-navigation `appear()` finds the level already open and keeps the cached
        // listing — fast and stale-tolerant. It runs for as long as the level is on screen, so
        // SwiftUI cancelling it on a push or pop withdraws the level's thumbnail work.
        .task { await model.appear() }
        .onDisappear { model.disappear() }
    }

    private var contentPhase: FileBrowseContentPhase {
        switch model.screen {
        case .loading, .wall: .wall
        case .cantOpen, .shareUnavailable, .signInRefused, .folderFailed, .empty: .status
        }
    }

    private func status(_ notice: FileBrowseNotice, systemImage: String) -> StatusStateView {
        StatusStateView(
            title: notice.title,
            systemImage: systemImage,
            message: notice.message,
            action: notice.passwordRecovery.map { label in
                StatusStateView.Action(label) { isEnteringPassword = true }
            }
        )
    }

    /// Rows of thumbnails warmed BEYOND the tile that just appeared — a perception buffer, not the
    /// whole folder (explicit user policy: scroll landings should be warm, but a huge directory must
    /// not fetch wall-to-wall; un-approached items wait until the viewport nears them).
    /// Cut to 3 rows while the system asks apps to defer non-essential prefetching.
    private var prefetchLookaheadRows: Int { prefersReducedResourceUsage ? 3 : 12 }

    /// Items past the tile that just appeared to warm: `prefetchLookaheadRows` rows of the wall.
    private var prefetchLookahead: Int {
        prefetchLookaheadRows * AppLayout.landscapeGridColumns(idiom: idiom)
    }

    private var showsSkeleton: Bool {
        if case .loading = model.screen { true } else { false }
    }

    /// One scroll view for the skeleton and the wall. The bar's large title follows the scroll
    /// view under it, and blinked when the arrival replaced that scroll view.
    private var listedLevel: some View {
        ScrollView {
            Group {
                if showsSkeleton {
                    // The wall's shape instead of a bare spinner. It carries the tvOS focus target:
                    // Menu mid-list must pop, not suspend the app.
                    FileBrowseLoadingSkeleton()
                } else {
                    wall
                }
            }
            .crossfadeStateSwap(showsSkeleton)
        }
        .scrollDisabled(showsSkeleton)
        // The share ROOT keeps the tvOS tab chrome, so it takes the root-chrome bypass to rest
        // at the same y as the chrome-less pushed levels — see `mediaWallContentMargins`.
        .mediaWallContentMargins(iosVertical: Space.s12, tvRootChromeBypass: path.isShareRoot)
    }

    private var wall: some View {
        VStack(spacing: 0) {
            // The sort chip stays OUTSIDE `.staleWhileRevalidate` below — that modifier
            // applies `.allowsHitTesting(false)` while refreshing, and a pushed tvOS level
            // hides the tab sidebar, so trapping the chip too would leave the level with
            // zero focusable elements for the length of the re-list (the tvOS empty-focus
            // trap this scoping avoids; mirrors `LibraryGridView.gridScrollContent`, whose
            // header controls sit outside its own `MediaGrid`-scoped modifier).
            #if os(tvOS)
            FileBrowseHeaderSortControls(model: model)
            #endif
            FileBrowseWallGrid(model: model, path: path, prefetchLookahead: prefetchLookahead)
                .modifier(FileBrowseRefreshDimModifier(model: model))
        }
    }
}

/// Grid observer kept separate from `FileBrowseRefreshDimModifier` and the sort controls so
/// `model.isRefreshing` and `model.sortMenu` updates never re-evaluate `FileBrowseGrid`.
private struct FileBrowseWallGrid: View {
    let model: FileBrowseViewModel
    let path: FileBrowsePath
    let prefetchLookahead: Int

    var body: some View {
        FileBrowseGrid(
            folders: model.folderGroup,
            videos: model.videoGroup,
            level: path,
            tileRevision: model.tileRevision,
            tile: { await model.tile(for: $0) },
            onMediaTileAppeared: { model.prefetchWindow(from: $0, lookahead: prefetchLookahead) },
            onPlay: { model.play($0) }
        )
    }
}

private struct FileBrowseRefreshDimModifier: ViewModifier {
    let model: FileBrowseViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.staleWhileRevalidate(isRefreshing: model.isRefreshing, reduceMotion: reduceMotion)
    }
}

#if os(tvOS)
private struct FileBrowseHeaderSortControls: View {
    let model: FileBrowseViewModel

    var body: some View {
        FileBrowseSortHeader(
            menu: model.sortMenu,
            onSelectField: { model.sortField = $0 },
            onSelectDirection: { model.sortDirection = $0 }
        )
    }
}
#else
private struct FileBrowseToolbarSortButton: View {
    let model: FileBrowseViewModel

    var body: some View {
        FileBrowseSortButton(
            menu: model.sortMenu,
            onSelectField: { model.sortField = $0 },
            onSelectDirection: { model.sortDirection = $0 }
        )
    }
}
#endif

/// The folders-then-media wall for one browse level. Standalone (plain inputs, no environment or network)
/// so it renders in a `#Preview` and stays the single place the two cell kinds + layout live.
/// Folders are compact `FolderBrowseCard`s wrapped in a `NavigationLink` to the child path; media use
/// the same `FileThumbnailTile` the library grid uses, wrapped in a play button. Each kind is its own
/// titled section so the boundary reads as an intentional group break, not a ragged half-empty row.
struct FileBrowseGrid: View {
    let folders: RowGroup<FileEntry>?
    let videos: RowGroup<Item>?
    /// The level being shown.
    let level: FileBrowsePath
    /// Moves on when a player session ends; each tile then reads itself again.
    let tileRevision: Int
    /// A video's picture, words, and progress.
    let tile: @MainActor (Item) async -> FileTile
    /// Fired when a media tile materialises in the lazy grid (its index in `videos`) — drives the
    /// owner's viewport-ahead prefetch window. Optional so previews need no prefetch plumbing.
    var onMediaTileAppeared: ((Int) -> Void)? = nil
    let onPlay: (Item) -> Void

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        // Folders above media, each in its own titled section at the dense landscape column count
        // (4-up on iPad). The section header turns the folder→media boundary into a deliberate break
        // (an incomplete folder row otherwise just reads as ragged empty space).
        VStack(alignment: .leading, spacing: AppLayout.sectionGap(idiom: idiom)) {
            if let folders {
                FileBrowseSection(folders.title) {
                    LazyVGrid(columns: columns, spacing: AppLayout.posterGridRowSpacing(idiom: idiom)) {
                        ForEach(folders.rows, id: \.self) { folder in
                            NavigationLink(value: level.child(named: folder.name)) {
                                FolderBrowseCard(name: folder.name)
                            }
                            // `pressableTileButton()`: iOS press-scale to match the same bounded,
                            // glyph-led tile idiom as the library grid; tvOS forwards to
                            // `tvPosterButton()`, unchanged.
                            .pressableTileButton()
                        }
                    }
                    // Each section grid is its own tvOS focus section so entering it (Down from
                    // the centered sort chip, or across the Folders→Videos boundary) diverts to
                    // the NEAREST tile. Without it the engine aims at the middle column, and a
                    // row sparser than that column index leaves Down with no candidate — focus
                    // strands on the chip. Mirrors the same modifier on `MediaGrid`.
                    .tvFocusSection()
                }
            }
            if let videos {
                FileBrowseSection(videos.title) {
                    LazyVGrid(columns: columns, spacing: AppLayout.posterGridRowSpacing(idiom: idiom)) {
                        // Indexed so a cell's materialisation can report its position for the
                        // prefetch window; identity stays the item's own id (not the offset), so
                        // moves under a re-sort animate as moves, not wholesale replacements.
                        ForEach(videos.rows.enumerated(), id: \.element.id) { index, item in
                            Button { onPlay(item) } label: {
                                // `.lockup()`: sibling label children on tvOS so the filename
                                // nudges clear of the focus lift (contained on iOS).
                                FileThumbnailTile(item: item, revision: tileRevision, load: { await tile($0) }, aspectRatio: MediaImage.landscape)
                                    .lockup()
                            }
                            // Same artwork-tile idiom as the library grid/search results — press-scale
                            // on iOS; tvOS forwards to `tvPosterButton()`, unchanged.
                            .pressableTileButton()
                            // `onAppear` on a lazy-grid cell fires at materialisation (viewport-near),
                            // which is exactly the "the user is approaching this row" signal the
                            // prefetch window keys on.
                            .onAppear { onMediaTileAppeared?(index) }
                        }
                    }
                    // Same nearest-tile entry divert as the Folders grid above.
                    .tvFocusSection()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var columns: [GridItem] { fileBrowseGridColumns(idiom: idiom) }
}

/// A titled group in the file-server browse wall (Folders / Videos), under the same heading as
/// every other wall of tiles.
///
/// Its own view (not a method on `FileBrowseGrid`) because `FileBrowseLoadingSkeleton` renders the
/// SAME container with placeholder leaves — the header type, its gap and the stack's alignment
/// are then one definition instead of two that drift (the skeleton rule).
struct FileBrowseSection<Content: View>: View {
    let title: String
    let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        VStack(alignment: .leading, spacing: AppLayout.focusSafeHeaderGap(idiom: idiom)) {
            Text(title)
                .font(.mediaSectionTitle)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// The browse wall's tile columns — dense 16:9 landscape cells at the idiom's column count.
/// Shared by `FileBrowseGrid` and the loading skeleton so the two can't lay out different walls.
func fileBrowseGridColumns(idiom: AppIdiom) -> [GridItem] {
    posterGridColumns(
        fixedColumns: AppLayout.landscapeGridColumns(idiom: idiom),
        columnSpacing: AppLayout.posterGridColumnSpacing(idiom: idiom)
    )
}

/// A folder cell sized to match the media tiles in the same wall: a 16:9 glyph card (a folder symbol
/// on the neutral file-server fill) with the name beneath, mirroring `MediaTile`'s thumbnail-over-title
/// layout so subfolders and videos align column-for-column. The big `LibraryBannerCard` is reserved
/// for the handful of top-level library banners; a directory of season folders wants this denser
/// tile, not a wall of two-up banners.
///
/// Internal (not private) so the skeleton ↔ wall parity preview in `LoadingSkeleton.swift` can
/// render the real folder cell in its loaded half.
struct FolderBrowseCard: View {
    let name: String

    var body: some View {
        // The tvOS-sibling / iOS-contained split lives in `TileLockup`; `.flatten(label:)` reproduces
        // this card's a11y exactly. tvOS: the name is its OWN label child (the `.borderless` lockup
        // only slides it clear of the lifted card when it is — contained, the focused card landed on
        // the name, the same suppression the search tiles and `FileThumbnailTile.Lockup` fixed). iOS:
        // the whole tile (glyph card + name + the gap between) collapses to one labelled element with
        // the tap shape, so the inter-element gap and the space beside a short name aren't dead.
        TileLockup(
            artwork: glyphCard,
            caption: { nameLabel },
            accessibility: .flatten(label: name),
            iOSContentShapeRadius: Radius.tile
        )
    }

    private var glyphCard: some View {
        ZStack {
            Color.fill
            Image(systemName: "folder.fill")
                .font(.folderGlyph)
                .foregroundStyle(Color.secondaryLabel)
        }
        .aspectRatio(MediaImage.landscape, contentMode: .fit)
        .clipShape(.rect(cornerRadius: Radius.tile))
        // tvOS system highlight masked to the tile's corners — pairs with `.borderless` (tvPosterButton).
        .tvPosterHighlight(cornerRadius: Radius.tile)
    }

    private var nameLabel: some View {
        Text(name)
            .font(.folderName)
            .foregroundStyle(Color.label)
            .lineLimit(2)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
/// Stub-data host for the browse grid (no network, no environment): a directory of season folders + a
/// wall of episodes so the dense 4-up landscape layout (folders on top, then media), both cell
/// kinds, and the column density are all verifiable. Media tiles show the gray placeholder, with the
/// third one partway and the fifth finished, so the bar and the check render too. The
/// `appIdiom: .regular` injection forces the iPad column count (the "4-up not 2-up" fix).
private struct FileBrowseGridPreview: View {
    private let ref = FileServerRef(
        id: ServerID(rawValue: "preview"),
        data: .smb(SMBServerData(host: "nas.local", username: "guest", domain: "", shares: ["Media"]))
    )
    private let folders: [FileEntry] = [
        FileEntry(name: "Winter 2024", isDirectory: true, size: 0, modifiedAt: nil),
        FileEntry(name: "Spring 2024", isDirectory: true, size: 0, modifiedAt: nil),
        FileEntry(name: "OVAs & Specials", isDirectory: true, size: 0, modifiedAt: nil),
        FileEntry(name: "Extras", isDirectory: true, size: 0, modifiedAt: nil),
        FileEntry(name: "Movies", isDirectory: true, size: 0, modifiedAt: nil),
    ]
    private let media: [Item] = [
        "The Grand Budapest Hotel (2014).mkv", "Sintel.2010.1080p.mp4", "Big Buck Bunny.webm",
        "Tears of Steel.mkv", "Cosmos Laundromat.mp4", "Spring.mkv", "Caminandes.webm",
    ].map { name in
        FileSource.item(
            from: FileEntry(name: name, isDirectory: false, size: 1_500_000_000, modifiedAt: nil),
            share: "Media", in: "Anime"
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                FileBrowseGrid(
                    folders: RowGroup(title: "Folders", rows: folders),
                    videos: RowGroup(title: "Videos", rows: media),
                    level: FileBrowsePath(ref: ref, share: "Media", path: "Anime"),
                    tileRevision: 0,
                    tile: { item in
                        switch media.firstIndex(of: item) {
                        case 2: FileTile.preview(item, length: .seconds(5400), progress: .partway(position: 2000, length: 5400))
                        case 4: FileTile.preview(item, length: .seconds(720), progress: .finished)
                        default: FileTile(listed: item)
                        }
                    },
                    onPlay: { _ in }
                )
                .padding(Space.s16)
            }
            .background(Color.background)
        }
        .environment(\.appIdiom, .regular)
    }
}

#Preview("SMB browse · folders + media", traits: .fixedLayout(width: 900, height: 760)) {
    FileBrowseGridPreview()
}

/// The share-root failure state (the #1 complement): opening a share that's gone server-side or
/// offline lands the library view here instead of a generic "Couldn't open" — same StatusStateView
/// the no-Home / no-network states use, with the recovery hint pointing back at Settings.
#Preview("SMB share unavailable", traits: .fixedLayout(width: 640, height: 520)) {
    StatusStateView(
        title: "Share Unavailable",
        systemImage: "externaldrive.badge.xmark",
        message: "The Media share isn’t available on nas.local. It may be offline, renamed, or no longer shared. If it’s gone for good, remove it from this server in Settings."
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.background)
    .preferredColorScheme(.dark)
}
#endif
