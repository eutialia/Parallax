import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

struct MovieDetailView: View {
    let itemID: ItemID
    let session: Session

    @Environment(AppModel.self) private var app
    @State private var movie: MovieDetailViewModel?

    var body: some View {
        DetailPage(
            phase: movie?.phase ?? .loading, isRefreshing: movie?.isRefreshing ?? false,
            session: session, reserve: .verbOnly
        ) {
            if let movie {
                HeroPlayButton(
                    title: movie.playButtonTitle,
                    longestTitle: ItemPlayButtonLabel.layoutReserveTitle(for: .verbOnly)
                ) {
                    movie.play()
                }
                HeroToggleButton(toggle: movie.favoriteToggle) { Task { await movie.toggleFavorite() } }
                HeroToggleButton(toggle: movie.playedToggle) { Task { await movie.togglePlayed() } }
            }
        } details: {
            if let info = movie?.info { DetailMetadataSection(info: info) }
        }
        .task {
            guard movie == nil else { return }
            let opened = await app.movieDetail(itemID, on: session)
            movie = opened
            await opened.load()
        }
    }
}
