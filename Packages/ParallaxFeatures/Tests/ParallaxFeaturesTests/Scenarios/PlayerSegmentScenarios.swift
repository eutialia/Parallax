import Foundation
import Observation
import os
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Player segments and episodes", .timeLimit(.minutes(1)))
struct PlayerSegmentScenarios {
    private static let episodeLength = Duration.seconds(50 * 60)
    private static let heatLength = Duration.seconds(170 * 60)

    private func openHeat(_ den: FakeJellyfinServer) async throws -> (AppWorld, PlayerViewModel) {
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        return (world, try await world.openPlayer())
    }

    @Test("inside an episode's outro the player offers the next episode, and a finale's outro offers nothing",
          arguments: [("Severance S1E1", true), ("Severance S1E2", false)])
    func outroOffersOnlyAnEpisodeThatExists(episode: String, hasNext: Bool) async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .outro(of: "Severance S1E1", from: 2900, to: 3000)
            .outro(of: "Severance S1E2", from: 2900, to: 3000)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play(episode, on: den)
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode != nil || player.previousEpisode != nil }

        try await world.streamPlays(at: .seconds(2950), of: Self.episodeLength)

        if hasNext {
            guard case .nextEpisode(let outro)? = player.segmentPrompt else {
                Issue.record("the outro offered \(String(describing: player.segmentPrompt))")
                return
            }
            #expect(outro.kind == .outro)
        } else {
            #expect(player.segmentPrompt == nil)
        }
    }

    @Test("a preview or a commercial the server holds over the recap never reaches the player, which asks only for intros, recaps and outros, so the recap's Skip button stays up",
          arguments: [MediaSegmentKind.preview, .commercial])
    func unaskedSegmentLeavesTheSkipButton(over kind: MediaSegmentKind) async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        if kind == .preview {
            den.preview(of: "Heat", from: 0, to: 120)
        } else {
            den.commercial(of: "Heat", from: 0, to: 120)
        }
        den.recap(of: "Heat", from: 30, to: 90)
        let (world, player) = try await openHeat(den)

        try await world.streamPlays(at: .seconds(60), of: Self.heatLength)

        try await world.until { player.segmentPrompt != nil }
        guard case .skip(let recap)? = player.segmentPrompt else {
            Issue.record("inside the recap the player offered \(String(describing: player.segmentPrompt))")
            return
        }
        #expect(recap.kind == .recap)
    }

    @Test("the Skip button shows for one countdown, stays down while the playhead is in the intro, and shows again after it leaves and comes back")
    func countdownSpendsTheSegmentUntilThePlayheadLeaves() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170).intro(of: "Heat", from: 0, to: 90)
        let (world, player) = try await openHeat(den)
        try await world.streamPlays(at: .seconds(30), of: Self.heatLength)
        try await world.until { player.segmentPromptGate.promptVisible(enabled: true) }

        let gate = player.segmentPromptGate
        let countdown = Task { await gate.runCountdown() }
        try await world.clock.waitForSleep(dueIn: SegmentPromptGate.countdown)
        world.clock.advance(by: SegmentPromptGate.countdown)
        await countdown.value
        #expect(!gate.promptVisible(enabled: true))

        try await world.streamPlays(at: .seconds(60), of: Self.heatLength)
        #expect(!gate.promptVisible(enabled: true))
        try await world.streamPlays(at: .seconds(120), of: Self.heatLength)
        #expect(player.segmentPrompt == nil)
        try await world.streamPlays(at: .seconds(30), of: Self.heatLength)
        #expect(gate.promptVisible(enabled: true))
    }

    @Test("a countdown cut short by the button hiding leaves the button to show again")
    func cancelledCountdownSpendsNothing() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170).intro(of: "Heat", from: 0, to: 90)
        let (world, player) = try await openHeat(den)
        try await world.streamPlays(at: .seconds(30), of: Self.heatLength)
        try await world.until { player.segmentPromptGate.promptVisible(enabled: true) }

        let gate = player.segmentPromptGate
        let countdown = Task { await gate.runCountdown() }
        try await world.clock.waitForSleep(dueIn: SegmentPromptGate.countdown)
        countdown.cancel()
        await countdown.value

        #expect(gate.promptVisible(enabled: true))
    }

    @Test("a dismissed recap's button shows again as the playhead runs straight into the intro, and back into the recap")
    func dismissedButtonShowsOnTheNextSegment() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .recap(of: "Heat", from: 0, to: 30)
            .intro(of: "Heat", from: 30, to: 90)
        let (world, player) = try await openHeat(den)
        try await world.streamPlays(at: .seconds(10), of: Self.heatLength)
        try await world.until { player.segmentPromptGate.promptVisible(enabled: true) }
        let gate = player.segmentPromptGate

        gate.expirePrompt()
        #expect(!gate.promptVisible(enabled: true))

        try await world.streamPlays(at: .seconds(40), of: Self.heatLength)
        #expect(player.segmentPrompt?.segment.kind == .intro)
        #expect(gate.promptVisible(enabled: true))
        try await world.streamPlays(at: .seconds(10), of: Self.heatLength)
        #expect(player.segmentPrompt?.segment.kind == .recap)
        #expect(gate.promptVisible(enabled: true))
    }

    @Test("the button names the segment it is for: running straight from the recap into the intro names the intro, and a surface that holds the button off names none")
    func theButtonNamesItsSegment() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .recap(of: "Heat", from: 0, to: 30)
            .intro(of: "Heat", from: 30, to: 90)
        let (world, player) = try await openHeat(den)
        try await world.streamPlays(at: .seconds(10), of: Self.heatLength)
        try await world.until { player.segmentPromptGate.promptVisible(enabled: true) }
        let gate = player.segmentPromptGate

        let recap = try #require(gate.shownSegmentID(enabled: true))
        #expect(gate.shownSegmentID(enabled: false) == nil)
        try await world.streamPlays(at: .seconds(40), of: Self.heatLength)

        let intro = try #require(gate.shownSegmentID(enabled: true))
        #expect(intro != recap)
        #expect(gate.shownSegmentID(enabled: false) == nil)
    }

    @Test("the button reads Skip Recap in a recap and Skip Intro in an intro, and pressing it seeks past the segment and puts the button down")
    func skipButtonReadsItsSegment() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .recap(of: "Heat", from: 0, to: 30)
            .intro(of: "Heat", from: 30, to: 90)
        let (world, player) = try await openHeat(den)
        try await world.streamPlays(at: .seconds(10), of: Self.heatLength)
        try await world.until { player.segmentButton != nil }

        #expect(player.segmentButton?.title == "Skip Recap")
        #expect(player.segmentButton?.subtitle == nil)
        #expect(player.segmentButton?.accessibilityLabel == "Skip Recap")
        #expect(player.segmentButton?.isNextEpisode == false)
        try await world.streamPlays(at: .seconds(40), of: Self.heatLength)
        #expect(player.segmentButton?.title == "Skip Intro")

        player.activateSegmentPrompt()

        #expect(!player.segmentPromptGate.promptVisible(enabled: true))
        try await world.until { world.engine.calls.contains("seek(90.0)") }
    }

    @Test("in an outro the button reads Next Episode with the episode it rolls into, and pressing it plays that episode")
    func nextButtonNamesTheEpisode() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .outro(of: "Severance S1E1", from: 2900, to: 3000)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode != nil }
        try await world.streamPlays(at: .seconds(2950), of: Self.episodeLength)
        let next = try #require(player.nextEpisode?.name)

        #expect(player.segmentButton?.title == "Next Episode")
        #expect(player.segmentButton?.subtitle == next)
        #expect(player.segmentButton?.accessibilityLabel == "Next Episode, \(next)")
        #expect(player.segmentButton?.isNextEpisode == true)

        player.activateSegmentPrompt()

        try await world.until { world.engines.count == 2 }
    }

    @Test("Previous Episode on a middle episode plays the one before it in a new stream, and the video surface shows that stream")
    func previousEpisodePlaysTheOneBefore() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [3])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E2", on: den)
        let player = try await world.openPlayer()
        #expect(player.supportsListNavigation)
        try await world.until { player.previousEpisode?.name == "Severance S1E1" && player.nextEpisode != nil }

        await player.playPrevious()

        try await world.until { player.title == "1. Severance S1E1" && world.engines.count == 2 }
        #expect(den.playbackRequests.map(\.item) == ["Severance S1E2", "Severance S1E1"])
        #expect(player.engine === world.engines.live)
        #expect(player.engine !== world.engines.first)
    }

    @Test("playback ticks that stay outside or inside the same segment do not notify observers of segmentPrompt")
    func segmentPromptStaysObservationSilentBetweenBoundaries() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .intro(of: "Heat", from: 60, to: 120)
        let (world, player) = try await openHeat(den)
        try await world.streamPlays(at: .seconds(10), of: Self.heatLength)
        #expect(player.segmentPrompt == nil)

        let outsideNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = player.segmentPrompt
        } onChange: {
            outsideNotified.withLock { $0 = true }
        }
        try await world.streamPlays(at: .seconds(25), of: Self.heatLength)
        #expect(!outsideNotified.withLock { $0 })

        try await world.streamPlays(at: .seconds(70), of: Self.heatLength)
        #expect(outsideNotified.withLock { $0 })
        #expect(player.segmentPrompt != nil)

        let insideNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = player.segmentPrompt
        } onChange: {
            insideNotified.withLock { $0 = true }
        }
        try await world.streamPlays(at: .seconds(85), of: Self.heatLength)
        #expect(!insideNotified.withLock { $0 })
    }
}
