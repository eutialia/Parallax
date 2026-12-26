import SwiftUI
import ParallaxCore
import ParallaxJellyfin
import ParallaxFeatures

/// What takes focus in the tab row: a tab, or the season menu at its end.
enum PlayerShelfRowFocus: Hashable {
    case tab(PlayerShelfTab)
    case seasons
}

/// The tabs under the bar's times, each opening its shelf in place, and the season chip at the
/// row's end while the Episodes shelf is open. They are the chips' glass capsules, words only;
/// the open one wears the chips' active look.
struct PlayerShelfTabs<SeasonChip: View>: View {
    let tabs: [PlayerShelfTab]
    let open: PlayerShelfTab?
    let metrics: PlayerMetrics
    let focus: FocusState<PlayerShelfRowFocus?>.Binding
    /// Reports each tab's frame in `"hud"` space (tvOS playhead-nearest focus targeting); nil on
    /// iOS/iPadOS where tab frames are never read.
    var onTabFrame: ((PlayerShelfTab, CGRect) -> Void)? = nil
    let choose: (PlayerShelfTab) -> Void
    /// A menu is open over the controls. The season chip hosts its own menu, so it is not
    /// disabled from here.
    let menuOpen: Bool
    @ViewBuilder let seasonChip: () -> SeasonChip

    var body: some View {
        HStack(spacing: metrics.chipRowGap) {
            ForEach(tabs) { tab in
                PlayerGlassChip(systemImage: nil, label: tab.title, isActive: open == tab, metrics: metrics,
                                accessibilityLabel: tab.title) { choose(tab) }
                    .accessibilityAddTraits(open == tab ? .isSelected : [])
                    .tvFocused(focus, equals: .tab(tab))
                    .modifier(FrameAnchor(key: tab, onChange: onTabFrame))
                    .disabled(menuOpen)
            }
            Spacer(minLength: 0)
            seasonChip()
        }
    }
}

/// The room the shelf takes, whatever it shows: one card, a picture with two lines under it. It
/// is laid out with the shelf closed too, so the controls know how far to rise before a card
/// exists, and switching tabs or seasons moves nothing. Uses the real lockup container on tvOS
/// so the measured height includes the native `.borderless` caption gap.
struct PlayerShelfSizer: View {
    let metrics: PlayerMetrics

    private var artwork: some View {
        Color.clear.frame(width: metrics.shelfCardWidth,
                          height: metrics.shelfCardWidth / MediaImage.landscape)
    }

    private var caption: some View {
        let fonts = TileCaptionFonts.player(metrics)
        return VStack(spacing: MediaTile.metadataLineSpacing) {
            Text(verbatim: " ").font(fonts.title)
            Text(verbatim: " ").font(fonts.detail)
        }
    }

    var body: some View {
        Group {
            #if os(tvOS)
            Button(action: {}) {
                TileLockup(artwork: artwork) { caption }
            }
            .tvPosterButton()
            .frame(width: metrics.shelfCardWidth)
            .disabled(true)
            #else
            TileContainedStack(artwork: artwork) { caption }
            #endif
        }
        .hidden()
        .accessibilityHidden(true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The open shelf: a row of cards under the tabs, scrolled to the one playing. Laid over a
/// `PlayerShelfSizer`.
struct PlayerShelf: View {
    let tab: PlayerShelfTab
    let vm: PlayerViewModel
    /// The Jellyfin session the episode cards' pictures load from; nil for a share film.
    let session: Session?
    let metrics: PlayerMetrics
    let play: (PlayerViewModel.PlaylistEntry) -> Void
    let seek: (PlayerChapterCard) -> Void

    private enum CardID: Hashable {
        case item(ItemID)
        case chapter(Chapter.ID)
    }

    @FocusState private var cardFocus: CardID?

    var body: some View {
        Group {
            switch tab {
            case .episodes: episodes
            case .videos: videos
            case .chapters: chapters
            }
        }
        .environment(\.tileCaptionFonts, .player(metrics))
    }

    // MARK: Episodes

    @ViewBuilder
    private var episodes: some View {
        switch vm.seasonShelf?.episodes {
        case .loading?:
            ProgressView()
                .tint(Color.onArt)
                .frame(height: pictureHeight)
                .padding(.horizontal, metrics.padX)
        case .failed(let message)?:
            HStack(spacing: metrics.chipRowGap) {
                Text(message)
                    .font(metrics.noticeFont)
                    .foregroundStyle(Color.playerSecondary)
                    .lineLimit(LineLimit.shelfNotice)
                PlayerGlassChip(systemImage: "arrow.clockwise", label: RetryWords.title, metrics: metrics,
                                accessibilityLabel: RetryWords.title) {
                    if let shown = vm.seasonShelf?.shown { vm.showSeason(shown) }
                }
            }
            .frame(height: pictureHeight)
            .padding(.horizontal, metrics.padX)
            .tvFocusSection()
        case .loaded(let episodes)?:
            let playing = vm.playingEntryID.flatMap { id in
                episodes.contains(where: { $0.id == id }) ? CardID.item(id) : nil
            }
            cardRow(selected: playing) {
                ForEach(episodes) { episode in
                    Button { play(.episode(episode)) } label: { episodeCard(episode) }
                        .pressableTileButton()
                        .environment(\.tileIsPlaying, episode.id == vm.playingEntryID)
                        .frame(width: metrics.shelfCardWidth)
                        .accessibilityAddTraits(episode.id == vm.playingEntryID ? .isSelected : [])
                        .id(CardID.item(episode.id))
                        .tvFocused($cardFocus, equals: .item(episode.id))
                }
            }
            // A new row per season: it opens at its start, or on the playing episode, not at
            // the last season's scroll offset.
            .id(vm.seasonShelf?.shown)
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private func episodeCard(_ episode: Episode) -> some View {
        if let session {
            let tile = vm.tile(for: episode)
            MediaTile(
                text: tile.text,
                imageRef: episode.imageRef(.primary),
                session: session,
                watched: tile.badge,
                aspectRatio: MediaImage.landscape,
                maxImageWidth: SeriesShelf.imageMaxWidth,
                maxImageRenderWidth: metrics.shelfCardWidth
            )
            .lockup()
            #if !os(tvOS)
            .contentShape(.rect(cornerRadius: Radius.tile))
            #endif
        }
    }

    // MARK: Videos

    private var videos: some View {
        cardRow(selected: vm.playingEntryID.map(CardID.item)) {
            ForEach(vm.shelfVideos) { video in
                Button { play(.video(video)) } label: {
                    FileThumbnailTile(item: video, revision: 0, load: { await vm.tile(for: $0) },
                                      listed: { vm.listedTile(for: $0) }, aspectRatio: MediaImage.landscape)
                        .lockup()
                }
                .pressableTileButton()
                .environment(\.tileIsPlaying, video.id == vm.playingEntryID)
                .frame(width: metrics.shelfCardWidth)
                .accessibilityAddTraits(video.id == vm.playingEntryID ? .isSelected : [])
                .id(CardID.item(video.id))
                .tvFocused($cardFocus, equals: .item(video.id))
            }
        }
    }

    // MARK: Chapters

    private var chapters: some View {
        let cards = vm.chapterCards
        return cardRow(selected: cards.first(where: \.isSelected).map { .chapter($0.id) }) {
            ForEach(cards) { card in
                Button { seek(card) } label: {
                    TileLockup(
                        artwork: PlayerChapterPicture(card: card, session: session, metrics: metrics) {
                            await vm.chapterFrame(for: $0, pixelHeight: $1)
                        },
                        caption: { MediaTile.metadataRow(card.text) },
                        accessibility: .flatten(label: card.text.accessibilityLabel),
                        iOSContentShapeRadius: Radius.tile
                    )
                }
                .pressableTileButton()
                .frame(width: metrics.shelfCardWidth)
                .accessibilityAddTraits(card.isSelected ? .isSelected : [])
                .id(CardID.chapter(card.id))
                .tvFocused($cardFocus, equals: .chapter(card.id))
            }
        }
    }

    // MARK: The row

    private var pictureHeight: CGFloat { metrics.shelfCardWidth / MediaImage.landscape }

    /// One horizontal row of cards, seated on `selected`, which tvOS also focuses.
    private func cardRow(selected: CardID?, @ViewBuilder cards: @escaping () -> some View) -> some View {
        ShelfCardRow(selected: selected, metrics: metrics, cardFocus: $cardFocus, cards: cards)
    }
}

/// Horizontal card strip seated via `ScrollPosition` once the viewport is laid out (avoiding
/// `ScrollViewReader` focus-engine feedback loops and lazy-stack first-frame misses).
private struct ShelfCardRow<ID: Hashable, Cards: View>: View {
    let selected: ID?
    let metrics: PlayerMetrics
    let cardFocus: FocusState<ID?>.Binding
    @ViewBuilder let cards: () -> Cards

    @State private var position = ScrollPosition(idType: ID.self)
    @State private var viewportReady = false
    @State private var didSeat = false

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: metrics.shelfCardGap) { cards() }
                .scrollTargetLayout()
        }
        .scrollPosition($position, anchor: .leading)
        .contentMargins(.horizontal, metrics.padX, for: .scrollContent)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        // A horizontal scroll view takes all the height it is offered, and a tile's picture
        // grows into it; the row is as tall as its cards.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: Bool.self) { $0.size.width > 0 } action: { viewportReady = $0 }
        #if os(tvOS)
        .focusSection()
        #endif
        .task(id: viewportReady) {
            guard viewportReady, !didSeat else { return }
            didSeat = true
            guard let selected else { return }
            position.scrollTo(id: selected, anchor: .leading)
            cardFocus.wrappedValue = selected
        }
    }
}

/// A chapter's picture: the server's, else the film's frame at its start, else a plain box
/// reading the chapter's place. The chapter under the playhead wears the playing mark.
struct PlayerChapterPicture: View {
    let card: PlayerChapterCard
    let session: Session?
    let metrics: PlayerMetrics
    let frame: (PlayerChapterCard, Int) async -> CGImage?

    @Environment(\.displayScale) private var displayScale
    @State private var frameImage: CGImage?
    @State private var hasNoFrame = false

    private var height: CGFloat { metrics.shelfCardWidth / MediaImage.landscape }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
        ZStack {
            Color.artworkPlaceholder
            picture
        }
        .frame(width: metrics.shelfCardWidth, height: height)
        .clipShape(shape)
        .overlay(shape.hairline())
        .playingMark(card.isSelected)
        .contentShape(shape)
        .tvPosterHighlight(cornerRadius: Radius.tile)
        .task(id: card.id) {
            guard card.picture == .frame else { return }
            let image = await frame(card, Int((height * displayScale).rounded(.up)))
            guard !Task.isCancelled else { return }
            withAnimation(.artworkReveal) {
                frameImage = image
                hasNoFrame = image == nil
            }
        }
    }

    @ViewBuilder
    private var picture: some View {
        switch card.picture {
        case .image(let ref)?:
            if let session {
                MediaImage(jellyfin: ref, session: session, maxWidth: Int(metrics.shelfCardWidth * ImageWidth.sharpestScale),
                           aspectRatio: MediaImage.landscape, renderPointWidth: metrics.shelfCardWidth)
            }
        case .frame?:
            if let frameImage {
                Image(decorative: frameImage, scale: displayScale)
                    .resizable()
                    .scaledToFill()
                    .frame(width: metrics.shelfCardWidth, height: height)
                    .clipped()
                    .transition(.opacity)
            } else if hasNoFrame {
                number
            }
        case nil:
            number
        }
    }

    private var number: some View {
        Text(card.number)
            .font(metrics.shelfNumberFont)
            .foregroundStyle(Color.playerSecondary)
    }
}
