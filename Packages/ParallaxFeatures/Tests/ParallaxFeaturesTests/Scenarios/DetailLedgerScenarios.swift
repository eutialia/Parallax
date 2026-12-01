import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// What a detail page shows below its hero: the prose column and the labeled ledger beside it.
@MainActor
@Suite("Detail ledger", .timeLimit(.minutes(1)))
struct DetailLedgerScenarios {
    @Test("a movie's ledger lists its genres as chips, then its director, studios and at most ten of its cast as text, never naming the director twice, and its title heads the overview")
    func movieLedger() async throws {
        let cast = (1...12).map { "Actor \($0)" }
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films", genres: ["Drama", "Sci-Fi"])
            .overview("Twelve shells.\nOne linguist.", of: "Arrival")
            .credits(of: "Arrival", directors: ["Denis Villeneuve"], cast: ["Denis Villeneuve"] + cast, studios: ["21 Laps", "FilmNation"])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Arrival")), on: try await world.session(on: den))
        await detail.load()

        let info = try #require(detail.info)
        #expect(info.hasContent)
        #expect(info.title == "Arrival")
        #expect(info.fields.map(\.label) == ["Genres", "Director", "Studios", "Cast & Crew"])
        #expect(info.fields.map(\.presentation) == [.chips, .text, .text, .text])
        #expect(info.fields.map(\.values) == [["Drama", "Sci-Fi"], ["Denis Villeneuve"], ["21 Laps", "FilmNation"], Array(cast.prefix(10))])
        let overview = try #require(info.overviewColumn(compact: true)?.overview)
        #expect(OverviewFormatting.paragraphs(from: overview) == ["Twelve shells.", "One linguist."])
    }

    @Test("a title whose only prose is its tagline still gets the section, with the tagline in the prose column and no placeholder")
    func taglineOnly() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films").overview("\n", of: "Heat").tagline(of: "Heat", "A Los Angeles crime saga")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Heat")), on: try await world.session(on: den))
        await detail.load()

        let info = try #require(detail.info)
        #expect(info.hasContent)
        #expect(info.fields.isEmpty)
        for compact in [true, false] {
            let column = try #require(info.overviewColumn(compact: compact))
            #expect(column.tagline == "A Los Angeles crime saga")
            #expect(column.overview == nil)
            #expect(column.placeholder == nil)
        }
    }

    @Test("a series' ledger has no Director row: its studios and its people, crew included, read as text, and a series with nothing to say has no section")
    func seriesLedger() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [1]).overview("Mark splits.", of: "Severance")
            .credits(of: "Severance", directors: ["Ben Stiller"], cast: ["Adam Scott"], studios: ["Red Hour"])
            .series("Pilot Only", in: "Shows", episodes: [1])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let severance = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: session)
        let bare = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Pilot Only")), on: session)
        await severance.load()
        await bare.load()

        let info = try #require(severance.info)
        #expect(info.title == "Severance")
        #expect(info.fields.map(\.label) == ["Studios", "Cast & Crew"])
        #expect(info.fields.map(\.presentation) == [.text, .text])
        #expect(info.fields.map(\.values) == [["Red Hour"], ["Ben Stiller", "Adam Scott"]])
        #expect(info.overviewColumn(compact: false)?.overview == "Mark splits.")
        #expect(bare.info == nil)
    }
}
