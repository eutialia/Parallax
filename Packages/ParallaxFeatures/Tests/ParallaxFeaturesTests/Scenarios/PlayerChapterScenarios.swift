import Observation
import os
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Player chapters", .timeLimit(.minutes(1)))
struct PlayerChapterScenarios {
    @Test("the scrub bar marks each chapter where it starts, once a playing frame tells it the length")
    func chapterTicksWaitForTheLength() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .chapters(of: "Heat", [("Opening", 0), (nil, 1800), ("Heist", 3600)])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        #expect(player.chapterFractions.isEmpty)

        try await world.streamIsReady(duration: .seconds(10200))
        #expect(player.chapterFractions.isEmpty)

        try await world.streamPlays(at: .seconds(10), of: .seconds(10200))
        #expect(player.chapterFractions == [0, 1800.0 / 10200, 3600.0 / 10200])
    }

    @Test("the next episode's bar carries none of the last episode's chapter marks")
    func nextEpisodeDropsTheLastOnesTicks() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .chapters(of: "Severance S1E1", [(nil, 0), ("Act Two", 1500)])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10), of: .seconds(3000))
        #expect(player.chapterFractions == [0, 0.5])
        try await world.until { player.nextEpisode != nil }

        await player.playNext()
        try await world.until { player.title == "2. Severance S1E2" && world.engines.count == 2 }
        #expect(player.titleContext?.series == "Severance")
        #expect(player.titleContext?.seasonSuffix == " · Season 1")
        #expect(player.chapterFractions.isEmpty)
        #expect(player.currentChapterID == nil)
        try await world.streamPlays(at: .seconds(10), of: .seconds(3000))

        #expect(player.chapterFractions.isEmpty)
    }

    @Test("playback ticks within the same chapter do not notify observers of currentChapterID, while crossing a chapter boundary does")
    func currentChapterIDStaysObservationSilentWithinSameChapter() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .chapters(of: "Heat", [("Opening", 0), ("Heist", 3600)])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10), of: .seconds(10200))
        let openingID = try #require(player.currentChapterID)

        let notified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = player.currentChapterID
        } onChange: {
            notified.withLock { $0 = true }
        }
        try await world.streamPlays(at: .seconds(25), of: .seconds(10200))
        #expect(!notified.withLock { $0 })
        #expect(player.currentChapterID == openingID)

        try await world.streamPlays(at: .seconds(3610), of: .seconds(10200))
        #expect(notified.withLock { $0 })
        #expect(player.currentChapterID != openingID)
    }
}
