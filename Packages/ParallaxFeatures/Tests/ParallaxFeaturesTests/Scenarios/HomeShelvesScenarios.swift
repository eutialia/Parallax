import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// Which progress shelves Home lists under its hero, and what each is called.
@MainActor
@Suite("Home shelves", .timeLimit(.minutes(1)))
struct HomeShelvesScenarios {
    @Test("Home lists Continue Watching, then Next Up, under their names")
    func bothShelves() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
            .library("Films").library("Shows", of: .shows)
            .movie("Heat", in: "Films").series("Severance", in: "Shows", episodes: [3])
            .watch("Heat", minutes: 40).finish("Severance S1E1")

        let shelves = try await Self.shelves(on: den)

        #expect(shelves.map(\.title) == ["Continue Watching", "Next Up"])
        #expect(shelves.map(\.shelf) == [.continueWatching, .nextUp])
        #expect(shelves.map { $0.items.map(\.item.displayTitle) } == [["Heat"], ["Severance S1E2"]])
        #expect(shelves.map { shelf in shelf.items.map { HomeShelfTile(item: $0.item, on: shelf.shelf).caption } }
            == [["80 min left"], ["S1 · E2 · 50 min"]])
    }

    @Test("a Next Up poster is its season's poster, else its series', else the episode's own still, and a movie's is its own")
    func shelfPosters() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
            .series("Andor", in: "Shows", episodes: [2]).series("Bluey", in: "Shows", episodes: [2])
            .series("Cosmos", in: "Shows", episodes: [2]).movie("Heat", in: "Films")
            .finish("Andor S1E1").finish("Bluey S1E1").finish("Cosmos S1E1").watch("Heat", minutes: 40)
            .artwork("Season 1").artwork("Andor").artwork("Bluey").artwork("Cosmos S1E2").artwork("Heat")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let home = try #require(world.app.home)

        let posters = Dictionary(uniqueKeysWithValues: home.nextUp.compactMap { sourced -> (String, String)? in
            guard case .episode(let episode) = sourced.item, let poster = sourced.item.homeShelfImageRef else { return nil }
            let owner = switch poster.itemID {
            case episode.seasonID: "season"
            case episode.seriesID: "series"
            case episode.id: "episode"
            default: "another item"
            }
            return (episode.seriesName ?? "", owner)
        })
        #expect(posters == ["Andor": "season", "Bluey": "series", "Cosmos": "episode"])
        #expect(home.continueWatching.map { $0.item.homeShelfImageRef?.itemID } == [ItemID(rawValue: den.itemID(of: "Heat"))])
    }

    @Test("a shelf with nothing on it is left out")
    func anEmptyShelfIsLeftOut() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films").watch("Heat", minutes: 40)

        let shelves = try await Self.shelves(on: den)

        #expect(shelves.map(\.title) == ["Continue Watching"])
    }

    private static func shelves(on den: FakeJellyfinServer) async throws -> [HomeShelfSection] {
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        return try #require(world.app.home).shelves
    }
}
