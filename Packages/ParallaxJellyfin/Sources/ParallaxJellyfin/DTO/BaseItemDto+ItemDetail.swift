import Foundation
import JellyfinAPI
import ParallaxCore

extension BaseItemDto {
    func toItemDetail() -> ItemDetail? {
        guard let type else { return nil }
        let tagline = taglines?.first
        let studioNames = (studios ?? []).compactMap(\.name)
        let peopleNames = (people ?? []).compactMap(\.name)
        // `BaseItemPerson.type` is the `PersonKind?` enum (`.director` = "Director"). Preserve the
        // SDK's order and dedupe — a person can be listed twice (e.g. director + writer credits).
        let directorNames = (people ?? [])
            .filter { $0.type == .director }
            .compactMap(\.name)
            .reduce(into: [String]()) { acc, name in if !acc.contains(name) { acc.append(name) } }
        let mappedChapters: [Chapter] = (chapters ?? []).enumerated().compactMap { i, ch in
            guard let ticks = ch.startPositionTicks else { return nil }
            return Chapter(index: i, name: ch.name, start: .microseconds(ticks / 10),
                           imageTag: ch.imageTag.map(ImageTag.init(rawValue:)))
        }
        let mappedTrickplay = Self.mapTrickplay(trickplay)

        switch type {
        case .movie:
            guard let movie = toMovie() else { return nil }
            return .movie(MovieDetail(
                movie: movie, tagline: tagline, studios: studioNames, directors: directorNames,
                people: peopleNames, chapters: mappedChapters, trickplay: mappedTrickplay))
        case .series:
            guard let series = toSeries() else { return nil }
            return .series(SeriesDetail(series: series, tagline: tagline, studios: studioNames, people: peopleNames))
        case .season:
            guard let season = toSeason() else { return nil }
            return .season(SeasonDetail(season: season, overview: overview))
        case .episode:
            guard let episode = toEpisode() else { return nil }
            return .episode(EpisodeDetail(
                episode: episode, people: peopleNames, chapters: mappedChapters, trickplay: mappedTrickplay))
        default:
            return nil
        }
    }

    private static func mapTrickplay(
        _ raw: [String: [String: TrickplayInfoDto]]?
    ) -> [String: [TrickplayInfo]] {
        guard let raw else { return [:] }
        var result: [String: [TrickplayInfo]] = [:]
        for (sourceID, byWidth) in raw {
            let infos = byWidth.values.compactMap { dto -> TrickplayInfo? in
                guard let width = dto.width,
                      let height = dto.height,
                      let tileWidth = dto.tileWidth,
                      let tileHeight = dto.tileHeight,
                      let thumbnailCount = dto.thumbnailCount,
                      let interval = dto.interval
                else { return nil }
                return TrickplayInfo(
                    width: width,
                    height: height,
                    tileWidth: tileWidth,
                    tileHeight: tileHeight,
                    thumbnailCount: thumbnailCount,
                    intervalMilliseconds: interval
                )
            }.sorted { $0.width < $1.width }
            if !infos.isEmpty {
                result[sourceID] = infos
            }
        }
        return result
    }
}
