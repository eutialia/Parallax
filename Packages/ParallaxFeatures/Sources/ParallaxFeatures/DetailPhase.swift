import ParallaxCore

/// What a movie's or a show's page has up.
public nonisolated enum DetailPhase: Equatable, Sendable {
    case loading
    case loaded(DetailHeader)
    case failed(title: String, message: String)
}

/// The top of the page: the picture, the name, and the line of facts under it.
public nonisolated struct DetailHeader: Equatable, Sendable {
    public let item: Item
    public let backdrop: ImageRef?
    public let poster: ImageRef?
    /// Nil when there are no facts to show.
    public let metadata: DetailMetadata?

    public init(movie: Movie) {
        self.init(
            item: .movie(movie), backdrop: movie.imageRef(.backdrop(index: 0)), poster: movie.imageRef(.primary),
            metadata: DetailMetadata(movie: movie)
        )
    }

    init(series: Series) {
        self.init(
            item: .series(series), backdrop: series.imageRef(.backdrop(index: 0)), poster: series.imageRef(.primary),
            metadata: DetailMetadata(series: series)
        )
    }

    private init(item: Item, backdrop: ImageRef?, poster: ImageRef?, metadata: DetailMetadata) {
        self.item = item
        self.backdrop = backdrop
        self.poster = poster
        self.metadata = metadata.isEmpty ? nil : metadata
    }
}
