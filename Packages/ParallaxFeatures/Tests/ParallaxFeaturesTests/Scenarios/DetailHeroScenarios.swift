import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// What a detail page's hero reads under the title: the fact line and the badges beside it.
@MainActor
@Suite("Detail hero", .timeLimit(.minutes(1)))
struct DetailHeroScenarios {
    @Test("a movie with subtitles reads its year, length and ratings in one line, and a CC badge VoiceOver reads as Subtitles available")
    func aMovieWithSubtitles() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films", year: 2016, minutes: 116)
            .rating(of: "Arrival", community: 7.9, official: "PG-13")
            .streams("Arrival", subtitles: [FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .srt(""))])

        let hero = try #require(try await Self.heroOf("Arrival", on: den))

        #expect(hero.line == "2016 · 116 min · ★ 7.9 · PG-13")
        #expect(hero.badges.map(\.label) == ["CC"])
        #expect(hero.badges.map(\.accessibilityLabel) == ["Subtitles available"])
    }

    @Test("a movie without subtitles or ratings reads its year and length, and has no badges")
    func aPlainMovie() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Arrival", in: "Films", year: 2016, minutes: 116)

        let hero = try #require(try await Self.heroOf("Arrival", on: den))

        #expect(hero.line == "2016 · 116 min")
        #expect(hero.badges.isEmpty)
    }

    private static func heroOf(_ title: String, on den: FakeJellyfinServer) async throws -> DetailMetadata? {
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let detail = await world.app.movieDetail(ItemID(rawValue: den.itemID(of: title)), on: try await world.session(on: den))
        await detail.appeared()
        return detail.phase.header?.metadata
    }
}
