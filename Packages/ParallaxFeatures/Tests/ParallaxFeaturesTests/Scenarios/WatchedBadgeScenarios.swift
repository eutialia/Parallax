import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Watched badge", .timeLimit(.minutes(1)))
struct WatchedBadgeScenarios {
    /// Each film runs ten hours, so a minute in is under 1% and a minute short of the end is over
    /// 99%.
    @Test("a library tile wears a ring while mid-watch and the check once watched, and says how much was watched, never 0% for a film started nor 100% for one not finished")
    func badgeSaysHowMuchWasWatched() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Alien", in: "Films", minutes: 600).movie("Brazil", in: "Films", minutes: 600)
            .movie("Heat", in: "Films", minutes: 600).movie("Ran", in: "Films", minutes: 600)
            .movie("Solaris", in: "Films", minutes: 600)
            .watch("Alien", minutes: 1).watch("Brazil", minutes: 300).watch("Heat", minutes: 599)
            .finish("Ran")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let grid = try await world.openLibrary("Films", on: den)
        await grid.load()

        let badges = Dictionary(uniqueKeysWithValues: grid.items.map { ($0.displayTitle, WatchedBadge($0)) })

        #expect(badges == [
            "Alien": .inProgress(1.0 / 600), "Brazil": .inProgress(0.5), "Heat": .inProgress(599.0 / 600), "Ran": .watched, "Solaris": .none,
        ])

        #expect(badges.mapValues(\.accessibilityValue) == [
            "Alien": "1% watched", "Brazil": "50% watched", "Heat": "99% watched", "Ran": "Watched", "Solaris": "",
        ])
        #expect(badges.mapValues(\.ring) == ["Alien": 0.05, "Brazil": 0.5, "Heat": 599.0 / 600, "Ran": nil, "Solaris": nil])
    }
}
