import ParallaxCore
import ParallaxJellyfin

/// One group of search results as the results screen lists it: Shows and Movies as posters,
/// Episodes as stills with the show and the time under them. A group with no results is not listed.
public nonisolated struct SearchSection: Equatable, Sendable, Identifiable {
    public enum Kind: Sendable { case shows, movies, episodes }

    public struct Tile: Equatable, Sendable, Identifiable {
        public let result: SourcedItem
        public let artwork: ImageRef?
        public let text: TileText
        public var id: SourcedItem.ID { result.id }
    }

    public let kind: Kind
    public let heading: SectionHeading
    public let tiles: [Tile]
    public var id: Kind { kind }
}

/// One scope the search can be narrowed to, and its word. The iPhone and iPad picker and the Apple
/// TV chip row list the same ones.
public nonisolated struct SearchScopeOption: Identifiable, Hashable, Sendable {
    public let scope: SearchScope
    public let title: String
    public var id: SearchScope { scope }

    public static let all: [SearchScopeOption] = [
        SearchScopeOption(scope: .all, title: "All"),
        SearchScopeOption(scope: .movies, title: "Movies"),
        SearchScopeOption(scope: .series, title: "Shows"),
        SearchScopeOption(scope: .episodes, title: "Episodes"),
    ]

    /// What VoiceOver calls the row of scopes.
    public static let groupLabel = "Search scope"
}

public extension AggregatedSearchResults {
    /// Shows, Movies, then Episodes, each listed only when something matched.
    var sections: [SearchSection] {
        let shows = series.compactMap { result -> SearchSection.Tile? in
            guard case .series(let show) = result.item else { return nil }
            return SearchSection.Tile(result: result, artwork: show.imageRef(.primary), text: .poster(show.title))
        }
        let films = movies.compactMap { result -> SearchSection.Tile? in
            guard case .movie(let movie) = result.item else { return nil }
            return SearchSection.Tile(result: result, artwork: movie.imageRef(.primary), text: .poster(movie.title))
        }
        // Neither the still nor the episode's name says which show it is, so the line under it does.
        let stills = episodes.compactMap { result -> SearchSection.Tile? in
            guard case .episode(let episode) = result.item else { return nil }
            return SearchSection.Tile(
                result: result, artwork: episode.stillFirstImageRef,
                text: .underArt(episode.name, leading: episode.seriesContextCaption, trailing: episode.timeCaption())
            )
        }
        return [(SearchSection.Kind.shows, "Shows", shows), (.movies, "Movies", films), (.episodes, "Episodes", stills)]
            .filter { !$0.2.isEmpty }
            .map { SearchSection(kind: $0.0, heading: SectionHeading(title: $0.1, count: $0.2.count, noun: "result"), tiles: $0.2) }
    }
}
