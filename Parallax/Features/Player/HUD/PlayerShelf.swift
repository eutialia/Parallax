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
    @Binding var frames: [PlayerShelfTab: CGRect]
    let choose: (PlayerShelfTab) -> Void
    @ViewBuilder let seasonChip: () -> SeasonChip

    var body: some View {
        HStack(spacing: metrics.chipRowGap) {
            ForEach(tabs) { tab in
                PlayerGlassChip(systemImage: nil, label: tab.title, isActive: open == tab, marksAtOnce: true,
                                metrics: metrics, accessibilityLabel: tab.title) { choose(tab) }
                    .accessibilityAddTraits(open == tab ? .isSelected : [])
                    .tvFocused(focus, equals: .tab(tab))
                    .modifier(FrameAnchor(key: tab, frames: $frames))
            }
            Spacer(minLength: 0)
            seasonChip()
        }
    }
}

/// The room the shelf takes, whatever it shows: one card, a picture with two lines under it. It
/// is laid out with the shelf closed too, so the controls know how far to rise before a card
/// exists, and switching tabs or seasons moves nothing.
struct PlayerShelfSizer: View {
    let metrics: PlayerMetrics

    var body: some View {
        TileContainedStack(artwork: Color.clear.frame(width: metrics.shelfCardWidth,
                                                      height: metrics.shelfCardWidth / MediaImage.landscape)) {
            VStack(spacing: MediaTile.metadataLineSpacing) {
                Text(verbatim: " ").font(MediaTile.metadataTitleFont)
                Text(verbatim: " ").font(MediaTile.metadataDetailFont)
            }
        }
        .hidden()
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
        switch tab {
        case .episodes: episodes
        case .videos: videos
        case .chapters: chapters
        }
    }

    // MARK: Episodes

    @ViewBuilder
    private var episodes: some View {
        switch vm.seasonShelf?.episodes {
        case .loading?:
            ProgressView()
                .tint(.white)
                .frame(height: pictureHeight)
                .padding(.horizontal, metrics.padX)
        case .failed(let message)?:
            HStack(spacing: metrics.shelfGap) {
                Text(message)
                    .font(.system(size: metrics.chipFontSize))
                    .foregroundStyle(.white.opacity(0.7))
                PlayerGlassChip(systemImage: "arrow.clockwise", label: "Retry", metrics: metrics,
                                accessibilityLabel: "Retry") {
                    if let shown = vm.seasonShelf?.shown { vm.showSeason(shown) }
                }
            }
            .frame(height: pictureHeight)
            .padding(.horizontal, metrics.padX)
        case .loaded(let episodes)?:
            cardRow(selected: vm.playingEntryID.map(CardID.item)) {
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
                        accessibility: .flatten(label: card.text.accessibilityLabel)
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

    /// One horizontal row of cards, opened on `selected`, which tvOS also focuses.
    private func cardRow(selected: CardID?, @ViewBuilder cards: @escaping () -> some View) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: metrics.shelfGap) { cards() }
            }
            .contentMargins(.horizontal, metrics.padX, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            // A horizontal scroll view takes all the height it is offered, and a tile's picture
            // grows into it; the row is as tall as its cards.
            .fixedSize(horizontal: false, vertical: true)
            #if os(tvOS)
            .focusSection()
            #endif
            .task {
                guard let selected else { return }
                proxy.scrollTo(selected, anchor: .leading)
                cardFocus = selected
            }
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

    private var height: CGFloat { metrics.shelfCardWidth / MediaImage.landscape }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
        ZStack {
            Color.artworkPlaceholder
            picture
        }
        .frame(width: metrics.shelfCardWidth, height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.separator, lineWidth: 1))
        .playingMark(card.isSelected)
        .contentShape(shape)
        .tvPosterHighlight(cornerRadius: Radius.tile)
        .task(id: card.id) {
            guard card.picture == .frame else { return }
            frameImage = await frame(card, Int((height * displayScale).rounded(.up)))
        }
    }

    @ViewBuilder
    private var picture: some View {
        switch card.picture {
        case .image(let ref)?:
            if let session {
                MediaImage(jellyfin: ref, session: session, maxWidth: Int(metrics.shelfCardWidth * 3),
                           aspectRatio: MediaImage.landscape, renderPointWidth: metrics.shelfCardWidth)
            }
        case .frame?:
            if let frameImage {
                Image(decorative: frameImage, scale: displayScale)
                    .resizable()
                    .scaledToFill()
                    .frame(width: metrics.shelfCardWidth, height: height)
                    .clipped()
            }
        case nil:
            Text(card.number)
                .font(.system(size: metrics.shelfCardWidth * 0.17, weight: .light).monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
        }
    }
}
