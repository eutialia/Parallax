import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxJellyfin
import Testing

@Suite("What the Home hero pitches, and what each pitch plays")
struct HomeHeroFeedProperties {
    private static let cases = 600
    private static let window = HomeHeroFeedBuilder.defaultImportWindow

    private static func feeds(seed: UInt64) -> [Gen.HeroFeed] {
        var random = SeededGenerator(seed: seed)
        return (0..<cases).map { _ in Gen.heroFeed(&random) }
    }

    /// A batch landed with its series when it holds a dated episode and either enough episodes
    /// landed within the window of each other (a bulk import), or its newest episode sits within
    /// the window of the series' own date, or of its oldest episode when the series has none. One
    /// undated drop on a series with no date is an episode, not a premiere.
    private static func landedTogether(seriesDate: Date?, episodes: [Episode], window: TimeInterval) -> Bool {
        let dates = episodes.compactMap(\.dateAdded)
        guard let newest = dates.max(), let oldest = dates.min() else { return false }
        if episodes.count == 1 && seriesDate == nil { return false }
        let bulk = episodes.count >= HomeHeroFeedBuilder.bulkImportEpisodeThreshold
            && newest.timeIntervalSince(oldest) <= window
        return bulk || abs(newest.timeIntervalSince(seriesDate ?? oldest)) <= window
    }

    /// The episode right after another: the next in its season, or the first of the next season.
    private static func follows(_ next: Episode, _ current: Episode) -> Bool {
        guard current.seriesID == next.seriesID,
              let season = current.parentIndexNumber, let index = current.indexNumber,
              let nextSeason = next.parentIndexNumber, let nextIndex = next.indexNumber else { return false }
        return (nextSeason == season && nextIndex == index + 1) || (nextSeason == season + 1 && nextIndex == 1)
    }

    /// What a series' pitch may read and play: its first episode when newly added, the fetched one
    /// if the batch was cut short, else the lowest season and number in the batch, specials last; its newest
    /// episode when it is a new episode. Episodes that tie are each a valid pick.
    private static func pitch(for series: Series, in feed: Gen.HeroFeed) -> (eyebrow: HeroEyebrow, targets: [Episode]) {
        let episodes = feed.episodes(of: series.id)
        guard landedTogether(seriesDate: series.dateAdded, episodes: episodes, window: window) else {
            let newest = episodes.map { $0.dateAdded ?? .distantPast }.max()
            return (.newEpisodeAvailable, episodes.filter { ($0.dateAdded ?? .distantPast) == newest })
        }
        if let first = feed.firstEpisodes[series.id.rawValue] { return (.newlyAdded, [first]) }
        let order = { (episode: Episode) in
            let season = episode.parentIndexNumber ?? .max
            return [season == 0 ? .max - 1 : season, episode.indexNumber ?? .max]
        }
        let lowest = episodes.map(order).min { $0.lexicographicallyPrecedes($1) }
        return (.newlyAdded, episodes.filter { order($0) == lowest })
    }

    private static func date(of entry: HomeHeroFeedEntry, in feed: Gen.HeroFeed) -> Date {
        switch entry.presentation {
        case .movie(let movie): movie.dateAdded ?? .distantPast
        case .series(let series): feed.episodes(of: series.id).compactMap(\.dateAdded).max() ?? .distantPast
        case .episode: .distantPast
        }
    }

    /// The user is already on it: a movie in Continue Watching, or a series in it, unless the pitch
    /// is a new episode that is the very next one after theirs.
    private static func isWatching(_ entry: HomeHeroFeedEntry, in feed: Gen.HeroFeed) -> Bool {
        switch (entry.presentation, entry.playTarget) {
        case (.movie(let movie), _):
            return feed.continueWatching.contains { $0.asMovie?.id == movie.id }
        case let (.series(series), .episode(target)):
            guard let current = feed.watchingEpisode(of: series.id) else { return false }
            return entry.eyebrow == .newlyAdded || !follows(target, current)
        default:
            return false
        }
    }

    @Test("the episodes fetched for the hero are four per pitch, held between a floor and a cap")
    func fetchLimit() {
        let floor = HomeHeroFeedBuilder.episodeLatestFetchLimit(presentationLimit: 0)
        let cap = HomeHeroFeedBuilder.episodeLatestFetchCap
        #expect(floor < cap)
        for pitches in -4...(cap + 4) {
            #expect(HomeHeroFeedBuilder.episodeLatestFetchLimit(presentationLimit: pitches) == min(cap, max(floor, pitches * 4)))
        }
    }

    @Test("a series counts as newly added exactly when its batch landed with it")
    func newlyAdded() {
        var random = SeededGenerator(seed: 0x4EAD)
        for _ in 0..<2_000 {
            let window = Gen.pick([0, 3_600, Self.window], &random)
            let seriesDate = Gen.maybe(Gen.heroDate(&random), &random)
            let episodes = Gen.list(0...5, &random) { random in
                Gen.heroEpisode(id: "e", seriesID: "s", season: 1, index: 1, date: Gen.maybe(Gen.heroDate(&random), &random, nilOneIn: 6), &random)
            }
            #expect(HomeHeroFeedBuilder.isNewlyAdded(seriesDate: seriesDate, episodes: episodes, window: window)
                == Self.landedTogether(seriesDate: seriesDate, episodes: episodes, window: window))
        }
    }

    @Test("the hero holds at most its limit, newest first, one pitch per movie or series")
    func shape() {
        for feed in Self.feeds(seed: 0x5A9E) {
            let entries = feed.entries
            let dates = entries.map { Self.date(of: $0, in: feed) }
            #expect(entries.count <= max(feed.limit, 0))
            #expect(zip(dates, dates.dropFirst()).allSatisfy { $0 >= $1 })
            #expect(Set(entries.map(\.presentation.id)).count == entries.count)
        }
    }

    /// A series row in the batch is metadata, an episode whose series never arrived has nothing to
    /// present, and a movie with no date has no place in a newest-first rail.
    @Test("a movie pitches and plays itself as newly added, and a series pitches from its metadata for episodes in the batch")
    func whatIsPitched() {
        for feed in Self.feeds(seed: 0x9175) {
            for entry in feed.entries {
                switch entry.presentation {
                case .movie(let movie):
                    #expect(feed.latest.contains(.movie(movie)) && movie.dateAdded != nil)
                    #expect(entry.playTarget == entry.presentation && entry.eyebrow == .newlyAdded)
                case .series(let series):
                    #expect(feed.seriesByID[series.id.rawValue] == series)
                    #expect(feed.episodes(of: series.id).isEmpty == false)
                case .episode:
                    Issue.record("an episode is pitched as itself: \(entry.presentation.id)")
                }
            }
        }
    }

    /// A premiere is pitched from its first episode whatever the user's progress on the newest.
    @Test("a series reads newly added when its batch landed with it and plays its first episode, else plays its newest")
    func eyebrowAndTarget() throws {
        for feed in Self.feeds(seed: 0xEB70) {
            for entry in feed.entries {
                guard case .series(let series) = entry.presentation else { continue }
                let pitch = Self.pitch(for: series, in: feed)
                let target = try #require(entry.playTarget.asEpisode)
                #expect(entry.eyebrow == pitch.eyebrow, "\(series.id)")
                #expect(pitch.targets.contains(target), "\(series.id) plays \(target.id)")
            }
        }
    }

    @Test("nothing the user is already watching is pitched, but the episode right after theirs is")
    func continueWatching() {
        for feed in Self.feeds(seed: 0xC0A7) {
            for entry in feed.entries {
                #expect(Self.isWatching(entry, in: feed) == false, "\(entry.presentation.id)")
            }
        }
    }

    /// Only pitches with one possible target are checked, so which of two tied episodes plays
    /// cannot decide whether a pitch should have been dropped.
    @Test("every pitch the user is not watching is shown, unless newer pitches fill the hero")
    func nothingMissing() {
        for feed in Self.feeds(seed: 0x1155) {
            let entries = feed.entries
            let shown = Set(entries.map(\.presentation.id))
            let oldestShown = entries.last.map { Self.date(of: $0, in: feed) }
            let movies = feed.latest.compactMap(\.asMovie).filter { $0.dateAdded != nil }
                .map { HomeHeroFeedEntry(presentation: .movie($0), playTarget: .movie($0), eyebrow: .newlyAdded) }
            let series = feed.seriesByID.values.filter { !feed.episodes(of: $0.id).isEmpty }.compactMap { series in
                let pitch = Self.pitch(for: series, in: feed)
                return pitch.targets.count == 1
                    ? HomeHeroFeedEntry(presentation: .series(series), playTarget: .episode(pitch.targets[0]), eyebrow: pitch.eyebrow)
                    : nil
            }
            for pitch in movies + series where !Self.isWatching(pitch, in: feed) && !shown.contains(pitch.presentation.id) {
                #expect(entries.count >= feed.limit && oldestShown.map { Self.date(of: pitch, in: feed) <= $0 } != false,
                        "\(pitch.presentation.id) is missing from \(entries.map(\.presentation.id))")
            }
        }
    }
}

private extension Gen.HeroFeed {
    var entries: [HomeHeroFeedEntry] {
        HomeHeroFeedBuilder.build(latestItems: latest, seriesByID: seriesByID, firstEpisodeBySeriesID: firstEpisodes,
                                  limit: limit, continueWatching: continueWatching)
    }
}

private extension Item {
    var asMovie: Movie? { if case .movie(let movie) = self { movie } else { nil } }
    var asEpisode: Episode? { if case .episode(let episode) = self { episode } else { nil } }
}
