import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxFeatures

@Suite("Merging several servers' lists")
struct SourcedItemMergeProperties {

    private static let cases = 500
    private static let sources = ["a", "b", "c"].map { makeJellyfinSource($0) }

    /// Up to three servers' lists, each newest-first as a server returns it, with some plays
    /// undated and some ids shared across servers.
    private static func lists(_ random: inout SeededGenerator) -> [[SourcedItem]] {
        sources.prefix(Int.random(in: 0...3, using: &random)).map { source in
            let dates = (0..<Int.random(in: 0...6, using: &random)).map { _ -> Date? in
                Bool.random(using: &random) && Bool.random(using: &random)
                    ? nil
                    : Date(timeIntervalSince1970: Double(Int.random(in: 0...8, using: &random)) * 60)
            }
            return dates.enumerated().map { index, date in
                let id = Bool.random(using: &random) ? "shared-\(index)" : "\(source.sourceID)-\(index)"
                return SourcedItem(item: makeMovieItem(id, positionTicks: 1, lastPlayed: date), source: source)
            }
        }
    }

    @Test("Continue Watching holds every item once, newest play first across servers, undated last, and equal dates in the order they came")
    func mergedByLastPlayed() {
        var random = SeededGenerator(seed: 0x6C_7374)
        for _ in 0..<Self.cases {
            let lists = Self.lists(&random)
            let input = lists.flatMap(\.self)
            let merged = [SourcedItem].mergedByLastPlayed(lists)

            #expect(merged.map(\.id).sorted { "\($0)" < "\($1)" } == input.map(\.id).sorted { "\($0)" < "\($1)" })
            let dates = merged.map(\.item.userData.lastPlayedDate)
            #expect(zip(dates, dates.dropFirst()).allSatisfy { earlier, later in
                switch (earlier, later) {
                case let (e?, l?): e >= l
                case (nil, _?): false
                case (_, nil): true
                }
            })
            for date in Set(dates) {
                #expect(merged.filter { $0.item.userData.lastPlayedDate == date }.map(\.id)
                    == input.filter { $0.item.userData.lastPlayedDate == date }.map(\.id))
            }
        }
    }

    @Test("an interleave takes one from each server in turn, the servers always in the order given, keeps each server's own order, and loses nothing")
    func interleaved() {
        var random = SeededGenerator(seed: 0x69_6C76)
        for _ in 0..<Self.cases {
            let lists = Self.lists(&random)
            let merged = [SourcedItem].interleaved(lists)

            #expect(merged.count == lists.map(\.count).reduce(0, +))
            for (source, list) in zip(Self.sources, lists) {
                #expect(merged.filter { $0.source.sourceID == source.sourceID }.map(\.id) == list.map(\.id))
            }
            let places = merged.map { item in
                lists.enumerated().compactMap { server, list in list.firstIndex(of: item).map { (round: $0, server: server) } }.first ?? (-1, -1)
            }
            #expect(zip(places, places.dropFirst()).allSatisfy { $0 < $1 })
        }
    }

    @Test("search interleaves movies, shows and episodes each on their own, tagged with their server, and patches only the server's own copy")
    func searchResults() {
        var random = SeededGenerator(seed: 0x73_7263)
        for _ in 0..<Self.cases {
            let perSource = Self.sources.prefix(Int.random(in: 0...3, using: &random)).map { source in
                let ids = { (kind: String) in
                    (0..<Int.random(in: 0...3, using: &random)).map { "\(kind)-\($0)" }
                }
                return (source: source, results: SearchResults(
                    movies: ids("movie").map { makeMovie($0) },
                    series: ids("series").map { makeSeries($0) },
                    episodes: ids("episode").map { makeEpisode($0) }
                ))
            }
            let merged = AggregatedSearchResults.interleaving(perSource)

            #expect(merged.movies == .interleaved(perSource.map { entry in
                entry.results.movies.map { SourcedItem(item: .movie($0), source: entry.source) }
            }))
            #expect(merged.series == .interleaved(perSource.map { entry in
                entry.results.series.map { SourcedItem(item: .series($0), source: entry.source) }
            }))
            #expect(merged.episodes == .interleaved(perSource.map { entry in
                entry.results.episodes.map { SourcedItem(item: .episode($0), source: entry.source) }
            }))

            guard let target = merged.movies.randomElement(using: &random) else { continue }
            let patched = merged.patching(itemID: target.item.id, source: target.source.sourceID) { $0.withFavorite(true) }
            #expect(zip(merged.movies, patched.movies).allSatisfy { before, after in
                after.item.userData.isFavorite == (before.id == target.id || before.item.userData.isFavorite)
            })
            #expect(patched.contains(itemID: target.item.id, source: target.source.sourceID))
        }
    }
}
