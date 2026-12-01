import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

@Suite("What a detail page is identified by, and which episodes sit either side of one")
struct ItemDetailProperties {
    private static let runs = 300

    /// The navigation stack matches a pushed detail against the item that opened it.
    @Test("a detail is identified by its model, a chapter by its index, and a copy with a new model keeps the rest")
    func identityAndCopies() {
        var random = SeededGenerator(seed: 0x1DE7)
        for _ in 0..<Self.runs {
            let chapters = (0..<Int.random(in: 0...3, using: &random)).map {
                Chapter(index: $0 * Int.random(in: 1...5, using: &random), name: Gen.maybe("Opening", &random), start: .seconds($0 * 600))
            }
            #expect(chapters.allSatisfy { $0.id == $0.index })
            let movie = MovieDetail(movie: Gen.movie(&random), tagline: Gen.maybe("t", &random), studios: ["Legendary"],
                                    directors: ["Nolan"], people: ["DiCaprio"], chapters: chapters)
            let series = SeriesDetail(series: Gen.series(&random), tagline: Gen.maybe("t", &random), studios: ["Sony"], people: ["Cranston"])
            let season = Gen.season(&random), episode = Gen.episode(&random)
            #expect(ItemDetail.movie(movie).id == movie.movie.id)
            #expect(ItemDetail.series(series).id == series.series.id)
            #expect(ItemDetail.season(SeasonDetail(season: season, overview: nil)).id == season.id)
            #expect(ItemDetail.episode(EpisodeDetail(episode: episode, people: [])).id == episode.id)

            let otherMovie = Gen.movie(&random), otherSeries = Gen.series(&random)
            #expect(movie.withMovie(otherMovie).movie == otherMovie)
            #expect(movie.withMovie(otherMovie).withMovie(movie.movie) == movie)
            #expect(series.withSeries(otherSeries).series == otherSeries)
            #expect(series.withSeries(otherSeries).withSeries(series.series) == series)
        }
    }

    /// The neighbours are the episodes either side in the server's aired-order window, never
    /// index arithmetic, which mishandles interleaved specials and season boundaries.
    @Test("an episode's neighbours are the ones either side of it in the window, and a window without it has none")
    func neighboursAreEitherSide() {
        var random = SeededGenerator(seed: 0xAD7E)
        for _ in 0..<Self.runs {
            let window = (0..<Int.random(in: 0...6, using: &random)).map { position in
                LibraryFixtures.episode(id: "e\(position)", indexNumber: Gen.index(&random))
            }
            let position = Int.random(in: -1...window.count, using: &random)
            let id = window.indices.contains(position) ? window[position].id : ItemID(rawValue: "absent")
            let adjacent = AdjacentEpisodes(around: id, in: window)
            guard window.indices.contains(position) else {
                #expect(adjacent == .none)
                continue
            }
            #expect(adjacent.previous == (position > 0 ? window[position - 1] : nil))
            #expect(adjacent.next == (position + 1 < window.count ? window[position + 1] : nil))
        }
    }
}
