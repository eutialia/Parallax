import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

struct SeriesDetailView: View {
    let itemID: ItemID
    let session: Session

    @Environment(AppModel.self) private var app
    @Environment(\.appIdiom) private var idiom
    @Environment(\.displayScale) private var displayScale
    @State private var series: SeriesDetailViewModel?

    var body: some View {
        DetailPage(
            phase: series?.phase ?? .loading, isRefreshing: series?.isRefreshing ?? false,
            session: session, reserve: .episodeNumbered
        ) {
            if let series {
                HeroPlayButton(title: series.playAction.title, longestTitle: series.playReserveTitle) {
                    series.play()
                }
                // With nothing to play yet, or at all, the button dims and says so but is never
                // disabled: that would open the page with focus on the heart.
                .accessibilityHint(series.playAction.accessibilityHint)
                .opacity(series.playAction.availability == .unavailable ? Dim.inactive : 1)
                HeroToggleButton(toggle: series.favoriteToggle) { Task { await series.toggleFavorite() } }
            }
        } details: {
            if let series {
                // A phone has no room for the facts beside the overview, so they follow the seasons.
                if let info = series.info {
                    DetailMetadataSection(info: info, part: idiom == .compact ? .overview : .all)
                }
                seasonEpisodeShelves(vm: series)
                if idiom == .compact, let info = series.info {
                    DetailMetadataSection(info: info, part: .ledger)
                }
            }
        }
        .task {
            guard series == nil else { return }
            let opened = await app.seriesDetail(itemID, on: session)
            series = opened
            await opened.load()
        }
    }

    @ViewBuilder
    private func seasonEpisodeShelves(vm: SeriesDetailViewModel) -> some View {
        if vm.episodesLoading {
            EpisodeListLoadingSkeleton()
        } else {
            // Hybrid eager/lazy: an eager stack over EVERY season built each shelf's ScrollView +
            // focus section up front, and the page's frame rate fell off linearly with season count
            // (device-reported at >5-6 seasons, tvOS Release). But a fully lazy stack risks Home's
            // device-verified focus trap (see `HomeView.content`): below-the-fold rows are never
            // materialized, so tvOS focus has nothing to move DOWN to. Splitting the difference —
            // shelf #1 eager (a guaranteed focus target under the hero/ledger), the rest lazy —
            // keeps focus reachable while deferring the expensive shelves: by the time shelf N is
            // focused on the ~⅓-viewport-tall rows, shelf N+1 is inside the lazy render window.
            let populated = vm.populatedSeasons
            VStack(alignment: .leading, spacing: AppLayout.sectionGap(idiom: idiom)) {
                if let first = populated.first {
                    seasonShelf(first, vm: vm, warmsArtwork: true)
                }
                LazyVStack(alignment: .leading, spacing: AppLayout.sectionGap(idiom: idiom)) {
                    ForEach(populated.dropFirst()) { season in
                        seasonShelf(season, vm: vm, warmsArtwork: false)
                    }
                }
            }
        }
    }

    /// One season's horizontal episode shelf. `warmsArtwork` prefetches the FIRST season's stills
    /// only — the shelf visible on open, matching Home's fixed-shelf scope; an unconditional
    /// per-shelf prefetch would fire for every materialized season at once on detail open
    /// (10 seasons ≈ 130 simultaneous requests contending with the hero + the visible shelf).
    /// Later seasons load on demand as their tiles appear.
    @ViewBuilder
    private func seasonShelf(_ season: Season, vm: SeriesDetailViewModel, warmsArtwork: Bool) -> some View {
        let episodes = vm.episodes(for: season.id)
        MetadataRow(
            title: season.name,
            items: episodes,
            tileWidth: AppLayout.seriesEpisodeTileWidth(idiom: idiom)
        ) { episode in
            // `MetadataRow` applies `.tvShelfItem()` (native `.borderless` lockup on
            // tvOS) to every item, so the inner style below only needs to win on iOS —
            // `pressableTileButton()` forwards to the same `tvPosterButton()` on tvOS
            // (byte-identical focus/lockup there) while giving this tile the same
            // touch-down press scale as its closest visual sibling, Home's Continue
            // Watching shelf.
            Button {
                vm.play(episode)
            } label: {
                // `.lockup()`: sibling label children on tvOS so the below-tile title
                // nudges clear of the focus lift (contained on iOS) — the metadata row
                // now under the tile makes this necessary (a bare thumbnail didn't).
                episodeCard(vm.tile(for: episode), artwork: episode.imageRef(.primary)).lockup()
            }
            .pressableTileButton()
            // Menu A′: same as the play-first episode menu elsewhere, minus "Go to
            // Series" (this IS that series' page). The VM already subscribes to
            // change events, so badges/progress react without extra wiring.
            .mediaTileContextMenu(
                item: .episode(episode),
                session: session,
                context: MediaTileMenuContext(showsGoToSeries: false)
            )
        }
        .prefetchArtwork(warmsArtwork ? episodeArtworkURLs(episodes) : [], session: session)
    }

    /// The exact artwork URLs this season shelf's episode tiles will request — the same ref
    /// (`imageRef(.primary)`), ceiling, render width, scale, and landscape aspect the tile feeds
    /// `MediaImage`, via the shared `ArtworkPrefetch.urls` so the warm-up hits the tiles' cache key.
    private func episodeArtworkURLs(_ episodes: [Episode]) -> [URL] {
        ArtworkPrefetch.urls(
            for: episodes,
            imageRef: { $0.imageRef(.primary) },
            serverURL: session.serverURL,
            ceiling: SeriesShelf.imageMaxWidth,
            renderPointWidth: AppLayout.seriesEpisodeTileWidth(idiom: idiom),
            displayScale: displayScale,
            aspectRatio: MediaImage.landscape
        )
    }

    /// A season-row episode tile. The one-text-region law puts the identity text BELOW the artwork
    /// (the indexed episode title on line one, time on line two) with only a bar-only progress band
    /// on the image — a same-series surface can afford the episode name a bare shelf caption can't.
    /// Returns `MediaTile` (not `some View`) so the call site can wrap it in `.lockup()` for tvOS.
    private func episodeCard(_ tile: SeriesDetailViewModel.EpisodeTile, artwork: ImageRef?) -> MediaTile {
        MediaTile(
            text: tile.text,
            imageRef: artwork,
            session: session,
            watched: tile.badge,
            aspectRatio: MediaImage.landscape,
            maxImageWidth: SeriesShelf.imageMaxWidth,
            // Trim the request to the tile's actual point width × display scale (capped at the @3x
            // ceiling), so a 2x panel doesn't decode the full @3x thumb. No visual change.
            maxImageRenderWidth: AppLayout.seriesEpisodeTileWidth(idiom: idiom)
        )
    }
}
