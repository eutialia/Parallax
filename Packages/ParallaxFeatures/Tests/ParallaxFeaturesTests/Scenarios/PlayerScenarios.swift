import CoreMedia
import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

@MainActor
@Suite("Player", .timeLimit(.minutes(1)))
struct PlayerScenarios {
    @Test("the server a video plays from revoking its token closes the player and tears its engine down")
    func serverSwitchClosesThePlayer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let attic = FakeJellyfinServer(name: "Attic").user("bo")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: try await world.session(on: den))
        try await world.openPlayer()
        let runtime = Duration.seconds(170 * 60)
        try await world.streamPlays(at: .seconds(600), of: runtime)
        try await world.until { den.playbackReports.count == 1 }

        den.revokeAllTokens()
        world.clock.advance(by: .seconds(10))
        // Not `streamPlays`: the report this beat sends closes the player, which may stop
        // consuming beats before it settles.
        world.engine.push(.playing(610, duration: .seconds(170 * 60)))

        try await world.until { world.app.router.activeServerID == ServerID(rawValue: attic.id) }
        #expect(world.app.playback.request == nil)
        try await world.until { world.engine.calls.contains("teardown") }
        #expect(world.engines.count == 1)
    }

    @Test("a player dismissed while it is still being built never starts playback")
    func dismissWhileBuildingNeverStarts() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: try await world.session(on: den))
        let request = try #require(world.app.playback.request)
        var ended = false
        let app = world.app
        let mounting = Task {
            await app.runPlayer(for: request) { _ in }
            ended = true
        }
        defer { mounting.cancel() }

        world.app.playback.dismiss()

        try await world.until { () async in ended || world.engines.count > 0 }
        #expect(world.engines.count == 0)
        #expect(den.playbackRequests.isEmpty)
    }

    @Test("a display that decodes Dolby Vision, connected between two plays, is offered to the server on the second")
    func hdrEligibilityChangeReachesTheNextPlay() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let heat = ItemID(rawValue: den.itemID(of: "Heat"))
        world.app.playback.play(heat, in: try await world.session(on: den))
        try await world.openPlayer()
        await world.closePlayer()

        try await world.connectDisplay(playing: .dolbyVision)
        world.app.playback.play(heat, in: try await world.session(on: den))
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        try await world.until { world.app.playback.request != nil }
        try await world.openPlayer()

        #expect(den.playbackRequests.map(\.acceptsDolbyVision) == [false, true])
    }

    @Test("a half-watched movie opens at its saved position, its progress reaches the server, and Home resumes where it was closed")
    func halfWatchedMovieResumesAndReportsItsStop() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170).watch("Heat", minutes: 42)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let session = try await world.session(on: den)
        let tile = try #require(world.app.home?.continueWatching.first)
        guard case .play(let heat) = MediaTileTap.resolve(tile.item, on: session, moviePlays: true) else {
            Issue.record("a Continue Watching movie opened its detail instead of playing")
            return
        }
        world.app.playback.play(heat, in: session)

        let player = try await world.openPlayer()
        #expect(player.title == "Heat")
        #expect(den.playbackRequests == [FakeJellyfinServer.PlaybackRequest(item: "Heat", startSeconds: 2520)])
        let asset = try #require(world.engine.loadedAssets.last)
        #expect(asset.url.path == "/Videos/\(heat.rawValue)/stream.mov,mp4,m4a,3gp,3g2,mj2")
        #expect(asset.startTime == .seconds(2520))

        try await world.streamIsReady(duration: .seconds(170 * 60))
        try await world.streamPlays(at: .seconds(2520), of: .seconds(170 * 60))
        try await world.streamPlays(at: .seconds(2580), of: .seconds(170 * 60))
        #expect(player.phase == .playing)
        try await world.until { den.playbackReports.count == 2 }
        #expect(den.playbackReports == [
            FakeJellyfinServer.PlaybackReport(.started, "Heat", at: 2520),
            FakeJellyfinServer.PlaybackReport(.progress, "Heat", at: 2580),
        ])

        await world.closePlayer()
        #expect(den.playbackReports.last == FakeJellyfinServer.PlaybackReport(.stopped, "Heat", at: 2580))
        try await world.until { world.minutesWatched("Heat") == 43 }
    }

    @Test("while a movie plays, its progress reaches the server at most once every 10 seconds")
    func progressReportsAreThrottledOnTheClock() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session)
        try await world.openPlayer()
        let runtime = Duration.seconds(170 * 60)

        try await world.streamIsReady(duration: runtime)
        try await world.streamPlays(at: .seconds(600), of: runtime)
        try await world.streamPlays(at: .seconds(601), of: runtime)
        world.clock.advance(by: .seconds(9))
        try await world.streamPlays(at: .seconds(610), of: runtime)
        world.clock.advance(by: .seconds(1))
        try await world.streamPlays(at: .seconds(611), of: runtime)

        try await world.until { den.playbackReports.count == 3 }
        #expect(den.playbackReports == [
            FakeJellyfinServer.PlaybackReport(.started, "Heat", at: 600),
            FakeJellyfinServer.PlaybackReport(.progress, "Heat", at: 601),
            FakeJellyfinServer.PlaybackReport(.progress, "Heat", at: 611),
        ])
    }

    @Test("Play from Beginning on a half-watched movie starts it at zero")
    func playFromBeginningStartsAtZero() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170).watch("Heat", minutes: 42)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        let heat = ItemID(rawValue: den.itemID(of: "Heat"))
        await world.app.perform(.playFromBeginning(heat), on: session)

        try await world.openPlayer()

        #expect(den.playbackRequests == [FakeJellyfinServer.PlaybackRequest(item: "Heat", startSeconds: nil)])
        #expect(world.engine.loadedAssets.last?.startTime == nil)
    }

    @Test("an episode that plays to its end rolls into the next one, and the title changes with it")
    func endedEpisodeAdvancesToTheNext() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Severance S1E1")), in: session)

        let player = try await world.openPlayer()
        #expect(player.title == "1. Severance S1E1")
        try await world.until { player.nextEpisode?.name == "Severance S1E2" }
        try await world.streamPlays(at: .seconds(49 * 60), of: .seconds(50 * 60))

        world.streamEnds()

        try await world.until { player.title == "2. Severance S1E2" && world.engines.count == 2 }
        try await world.until { world.engine.calls.contains("play") }
        #expect(player.phase == .loading)
        #expect(den.playbackRequests.map(\.item) == ["Severance S1E1", "Severance S1E2"])
        #expect(den.playbackReports.contains(FakeJellyfinServer.PlaybackReport(.stopped, "Severance S1E1", at: 49 * 60)))
        #expect(world.app.playback.request != nil)
    }

    @Test("the last episode of a series playing to its end closes the player instead of advancing")
    func endedFinaleClosesThePlayer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Severance S1E2")), in: session)

        let player = try await world.openPlayer()
        try await world.until { player.previousEpisode?.name == "Severance S1E1" }
        #expect(player.nextEpisode == nil)
        try await world.streamPlays(at: .seconds(49 * 60), of: .seconds(50 * 60))

        world.streamEnds()

        try await world.until { world.app.playback.request == nil }
        #expect(player.playbackDidComplete)
        #expect(world.engines.count == 1)
        #expect(den.playbackRequests.map(\.item) == ["Severance S1E2"])
        try await world.until { world.engine.calls.contains("teardown") }
        try await world.until { den.playbackReports.last?.kind == .stopped }
        #expect(den.playbackReports.last == FakeJellyfinServer.PlaybackReport(.stopped, "Severance S1E2", at: 49 * 60))
    }

    @Test("an episode that ends while the closed player slides out leaves on its last frame, without rolling into the next")
    func episodeEndingDuringTheSlideOutStaysClosed() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Severance S1E1")), in: try await world.session(on: den))
        let request = try #require(world.app.playback.request)
        let shown = ShownPlayer()
        let app = world.app
        // The root host, which keeps the player mounted until its slide-out has finished.
        let host = Task { await app.runPlayer(for: request) { shown.player = $0 } }
        world.playerSlidesIn()
        try await world.until { world.engines.count == 1 && world.engine.calls.contains("play") }
        let player = try #require(shown.player)
        try await world.until { player.nextEpisode?.name == "Severance S1E2" }
        try await world.streamPlays(at: .seconds(49 * 60), of: .seconds(50 * 60))

        world.app.playback.dismiss()
        world.streamEnds()
        try await world.engine.settle()

        #expect(!player.showsLoadingScrim)
        host.cancel()
        await host.value
        #expect(world.engines.count == 1)
        #expect(den.playbackRequests.map(\.item) == ["Severance S1E1"])
    }

    @Test("Next Episode pressed while the ended episode's stop report is still on its way opens the next episode once")
    func nextPressedAsTheEpisodeEndsAdvancesOnce() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .library("Films").movie("Heat", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Severance S1E1")), in: try await world.session(on: den))
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode?.name == "Severance S1E2" }
        try await world.streamPlays(at: .seconds(49 * 60), of: .seconds(50 * 60))
        den.holdResponses(to: .playbackStops)
        world.streamEnds()
        try await world.until { den.heldResponseCount == 1 }

        await player.playNextEpisode()
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }
        try await world.streamPlays(at: .seconds(60), of: .seconds(50 * 60))
        let cleared = world.nowPlaying.clearCount
        den.releaseResponses()
        try await world.until { den.playbackReports.contains(FakeJellyfinServer.PlaybackReport(.stopped, "Severance S1E1", at: 49 * 60)) }
        // A request sent after the stop report was answered comes back after the player has heard that answer.
        await world.app.movieDetail(ItemID(rawValue: den.itemID(of: "Heat")), on: try await world.session(on: den)).load()

        #expect(world.nowPlaying.clearCount == cleared)
        #expect(player.title == "2. Severance S1E2")
        #expect(!player.showsLoadingScrim)
        await world.closePlayer()
        #expect(world.engines.count == 2)
        #expect(den.playbackRequests.map(\.item) == ["Severance S1E1", "Severance S1E2"])
    }

    @Test("closing the player while it hands off to the next episode closes it for good")
    func closeDuringEpisodeHandoffStaysClosed() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .streams("Severance S1E1", by: .transcode)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Severance S1E1")), in: session)
        weak var player = try await world.openPlayer()
        try await world.until { player?.nextEpisode?.name == "Severance S1E2" }
        try await world.streamPlays(at: .seconds(49 * 60), of: .seconds(50 * 60))
        den.holdResponses(to: .encodingKills)
        world.streamEnds()
        try await world.until { den.heldResponseCount == 1 }

        let closing = world.dismissPlayer()
        den.releaseResponses()
        await closing.value
        try await world.until { () async in player == nil }

        #expect(world.engines.count == 1)
        #expect(den.playbackRequests.map(\.item) == ["Severance S1E1"])
        #expect(world.audioSession.calls == [.activate, .deactivate])
    }

    @Test("a player whose view goes away without a dismissal still ends its audio")
    func viewGoingAwayEndsTheAudio() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: try await world.session(on: den))
        let request = try #require(world.app.playback.request)
        let app = world.app
        let mounted = Task {
            await app.runPlayer(for: request) { _ in }
        }
        world.playerSlidesIn()
        try await world.until { world.engines.count == 1 && world.engine.calls.contains("play") }
        try await world.streamPlays(at: .seconds(600), of: .seconds(170 * 60))

        mounted.cancel()
        await mounted.value

        #expect(world.engine.calls.filter { ["play", "pause", "teardown"].contains($0) }.suffix(2) == ["pause", "teardown"])
        #expect(world.audioSession.calls == [.activate, .deactivate])
        #expect(den.playbackReports.last == FakeJellyfinServer.PlaybackReport(.stopped, "Heat", at: 600))
    }

    @Test("a closed player's audio is gone before the next pick plays, while its stop report is still on the wire")
    func closedPlayersAudioEndsBeforeTheNextPlays() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170).movie("Ran", in: "Films", minutes: 162)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session)
        try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(170 * 60))
        try await world.until { den.playbackReports.count == 1 }
        den.holdResponses(to: .playbackStops)

        let closing = world.dismissPlayer()
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: session)
        try await world.until { den.heldResponseCount == 1 }
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        try await world.until { world.app.playback.request != nil }
        try await world.openPlayer()
        den.releaseResponses()
        await closing.value

        #expect(world.audioSession.calls == [.activate, .deactivate, .activate])
        #expect(den.playbackReports == [
            FakeJellyfinServer.PlaybackReport(.started, "Heat", at: 600),
            FakeJellyfinServer.PlaybackReport(.stopped, "Heat", at: 600),
        ])
    }

    /// The next pick used to open on a fixed 600 ms grace, and an engine teardown can run for
    /// seconds; the old session's audio deactivation then landed on the new player's audio.
    @Test("a pick made while the closed player's engine is still tearing down opens once that teardown ends")
    func nextPickWaitsForTheClosedEngine() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170).movie("Ran", in: "Films", minutes: 162)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session)
        try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(170 * 60))
        let closed = world.engine
        closed.hold(.teardown)

        let closing = world.dismissPlayer()
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: session)
        await waitUntil("the closed engine's teardown never parked") { closed.hasParked(.teardown) }
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        try await world.until { !world.app.playback.isPlayerPresent || world.app.playback.request != nil }

        #expect(world.app.playback.request == nil, "the next player opened over a teardown still in flight")
        #expect(world.audioSession.calls == [.activate])

        closed.release(.teardown)
        try await world.until { world.app.playback.request != nil }
        #expect(world.audioSession.calls == [.activate, .deactivate])
        try await world.openPlayer()
        await closing.value

        #expect(world.engines.count == 2)
        #expect(world.audioSession.calls == [.activate, .deactivate, .activate])
    }

    @Test("after the player rolls into the next episode, the next pick still waits for its engine teardown")
    func nextPickWaitsAfterAnEpisodeAdvance() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .library("Films").movie("Ran", in: "Films", minutes: 162)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Severance S1E1")), in: session)
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode?.name == "Severance S1E2" }
        try await world.streamPlays(at: .seconds(49 * 60), of: .seconds(50 * 60))
        world.streamEnds()
        try await world.until { world.engines.count == 2 }
        try await world.streamPlays(at: .seconds(60), of: .seconds(50 * 60))
        let closed = world.engine
        closed.hold(.teardown)
        let audioBeforeClose = world.audioSession.calls

        let closing = world.dismissPlayer()
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: session)
        await waitUntil("the closed engine's teardown never parked") { closed.hasParked(.teardown) }
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        try await world.until { !world.app.playback.isPlayerPresent || world.app.playback.request != nil }

        #expect(world.app.playback.request == nil, "the next player opened over a teardown still in flight")

        closed.release(.teardown)
        try await world.until { world.app.playback.request != nil }
        try await world.openPlayer()
        await closing.value

        #expect(world.audioSession.calls == audioBeforeClose + [.deactivate, .activate])
    }

    @Test("closing the player while the next episode is still starting holds the next pick until that start has ended its audio")
    func nextPickWaitsForAnEpisodeStartCutShort() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .library("Films").movie("Ran", in: "Films", minutes: 162)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Severance S1E1")), in: session)
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode?.name == "Severance S1E2" }
        try await world.streamPlays(at: .seconds(49 * 60), of: .seconds(50 * 60))
        world.audioSession.activation.arm()
        world.streamEnds()
        await waitUntil("the next episode's activation never parked") { world.audioSession.activation.hasParked }

        let closing = world.dismissPlayer()
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: session)
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        await waitUntil("the closing teardown never ended the audio") {
            world.audioSession.calls == [.activate, .deactivate, .deactivate]
        }
        try await world.until { !world.app.playback.isPlayerPresent || world.app.playback.request != nil }

        #expect(world.app.playback.request == nil, "the next player opened while the cut-short start could still end its audio")

        world.audioSession.activation.open()
        try await world.until { world.app.playback.request != nil }
        try await world.openPlayer()
        await closing.value

        // `closing` has joined the cut-short start, so every call the closed player makes is in.
        let calls = world.audioSession.calls
        #expect(calls.last == .activate && calls.dropLast().last == .deactivate,
                "the closed player reached the audio session after the next one activated it: \(calls)")
    }

    @Test("closing the player while the next episode's start waits on the display holds the next pick until that start has ended its audio")
    func nextPickWaitsForAFailedEpisodeStart() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .streams("Severance S1E2", by: .transcode)
            .library("Films").movie("Ran", in: "Films", minutes: 162)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Severance S1E1")), in: session)
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode?.name == "Severance S1E2" }
        try await world.streamPlays(at: .seconds(49 * 60), of: .seconds(50 * 60))
        world.engines.holdsLoads = true
        world.streamEnds()
        // The next episode's start has activated audio, and its load waits on the display.
        await waitUntil("the next episode's load never parked") {
            world.engines.count == 2 && world.engine.hasParked(.load)
        }
        world.engines.holdsLoads = false
        let starting = world.engine

        let closing = world.dismissPlayer()
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: session)
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        await waitUntil("the closing teardown never ended the audio") {
            world.audioSession.calls == [.activate, .deactivate, .activate, .deactivate]
        }
        try await world.until { !world.app.playback.isPlayerPresent || world.app.playback.request != nil }

        #expect(world.app.playback.request == nil, "the next player opened while the waiting start could still end its audio")

        // The close tore the engine down, so the load fails once the display has switched.
        starting.release(.load)
        try await world.until { world.app.playback.request != nil }
        try await world.openPlayer()
        await closing.value

        // `closing` has joined the failed start, so every call the closed player makes is in.
        let calls = world.audioSession.calls
        #expect(calls.last == .activate && calls.dropLast().last == .deactivate,
                "the closed player reached the audio session after the next one activated it: \(calls)")
    }

    @Test("closing the player re-reads Home's progress only once the server has the stop report")
    func homeRefreshesAfterTheStopReportLands() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170).watch("Heat", minutes: 42)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: try await world.session(on: den))
        try await world.openPlayer()
        let runtime = Duration.seconds(170 * 60)
        try await world.streamPlays(at: .seconds(2520), of: runtime)
        try await world.streamPlays(at: .seconds(2580), of: runtime)
        try await world.until { den.playbackReports.count == 2 }
        // Inside the 10 s progress throttle: only the stop report carries this position.
        try await world.streamPlays(at: .seconds(2700), of: runtime)
        den.holdResponses(to: .playbackStops)

        let closing = world.dismissPlayer()
        try await world.until { den.heldResponseCount == 1 }
        den.releaseResponses()
        await closing.value

        try await world.until { world.minutesWatched("Heat") == 45 }
    }

    @Test("inside the intro the player offers to skip it, and skipping lands just past it")
    func skipIntroSeeksPastIt() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170).intro(of: "Heat", from: 0, to: 90)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session)
        let player = try await world.openPlayer()

        try await world.streamPlays(at: .seconds(30), of: .seconds(170 * 60))
        try await world.until { player.segmentPrompt != nil }
        guard case .skip(let intro)? = player.segmentPrompt else {
            Issue.record("the intro offered \(String(describing: player.segmentPrompt)) instead of Skip")
            return
        }
        #expect(intro.kind == .intro)
        #expect(intro.endSeconds == 90)

        await player.skipActiveSegment()
        try await world.engine.settle()

        #expect(world.engine.calls.contains("seek(90.0)"))
        #expect(player.flight == nil, "the bar never settled on the engine's landing")
        #expect(CMTimeGetSeconds(player.currentPosition) == 90)
        #expect(player.segmentPrompt == nil)
    }

    @Test("a FLAC track on a transcode is copied where AVPlayer plays FLAC, and re-encoded to AAC where it does not",
          arguments: [
            ([.aac, .ac3, .eac3, .flac], false),
            ([.aac, .ac3, .eac3], true),
          ] as [(Set<AudioCodec>, Bool)])
    func transcodeFLACTrackFollowsTheDevicesFLACSupport(audioCodecs: Set<AudioCodec>, reencoded: Bool) async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese", codec: "flac"),
            ])
        let avPlayer = AVPlayerSupport(
            containers: [.mp4, .mov, .hls], videoCodecs: [.h264, .hevc], audioCodecs: audioCodecs
        )
        let world = try await AppWorld.launch(signedIn: [(den, "ana")], avPlayer: avPlayer)
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: session)
        let player = try await world.openPlayer()

        let track = try #require(player.availableAudioTracks.first)
        #expect(track.isTranscode == reencoded)
        #expect(track.transcodeTarget == (reencoded ? "AAC" : nil))
    }

    @Test("choosing another audio track on a transcode reloads the stream where it was, and the choice sticks")
    func audioSwitchOnATranscodeReloadsInPlace() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English"),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: session)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        #expect(player.availableAudioTracks.map(\.displayName) == ["Japanese", "English"])
        #expect(player.selectedAudioTrack?.displayName == "Japanese")
        let english = try #require(player.availableAudioTracks.last)

        await player.selectAudioTrack(english)

        #expect(den.playbackRequests == [
            FakeJellyfinServer.PlaybackRequest(item: "Ran", startSeconds: nil),
            FakeJellyfinServer.PlaybackRequest(
                item: "Ran", startSeconds: 600, audioStreamIndex: 2, mediaSourceID: "source-\(den.itemID(of: "Ran"))"),
        ])
        #expect(world.engines.count == 1)
        #expect(world.engine.loadedAssets.last?.startTime == .seconds(600))
        #expect(player.selectedAudioTrack?.displayName == "English")
        #expect(player.loaderTitle == "Switching audio")

        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        #expect(player.phase == .playing)
        #expect(player.selectedAudioTrack?.displayName == "English")
    }

    @Test("a subtitle switch that reloads the stream says it is switching subtitles, and names the pick")
    func subtitleReloadCaptionNamesTheSubtitle() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, subtitles: [
                FakeJellyfinServer.SubtitleTrack(language: "fra", title: "French", .image),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: session)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        let burnIn = try #require(player.availableSubtitleTracks.first)

        await player.selectSubtitleTrack(burnIn)

        #expect(player.loaderTitle == "Switching subtitles")
        #expect(player.loaderSubtitle == "French")

        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        await player.selectSubtitleTrack(nil)

        #expect(player.loaderTitle == "Switching subtitles")
        #expect(player.loaderSubtitle == "Off")
    }

    @Test("skipping to the next episode while the first is still opening leaves the next one's audio on")
    func nextEpisodeDuringTheFirstOpenKeepsItsAudio() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Severance S1E1")), in: try await world.session(on: den))
        let request = try #require(world.app.playback.request)
        den.holdResponses(to: .playbackInfo)
        var player: PlayerViewModel?
        let app = world.app
        let mounting = Task {
            await app.runPlayer(for: request) { player = $0 }
        }
        world.playerSlidesIn()
        try await world.until { den.heldResponseCount == 1 && player?.nextEpisode?.name == "Severance S1E2" }

        let skipping = Task { await player?.playNextEpisode() }
        try await world.until { den.heldResponseCount == 2 }
        den.releaseResponses()
        await skipping.value
        try await world.until { player?.title == "2. Severance S1E2" && world.engine.calls.contains("play") }
        app.playback.dismiss()
        mounting.cancel()
        await mounting.value

        // The opening start, the teardown the skip ran, the next episode's start, the close.
        #expect(world.audioSession.calls == [.activate, .deactivate, .activate, .deactivate])
    }

    @Test("after an in-place reload, a beat the replaced stream still had in flight doesn't move the player")
    func staleBeatAfterAnInPlaceReloadIsDropped() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English"),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: session)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        let replaced = world.engine.session
        await player.selectAudioTrack(try #require(player.availableAudioTracks.last))
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))

        world.engine.push(.playing(30, duration: .seconds(162 * 60)), from: replaced)
        try await world.engine.settle()

        #expect(world.engines.count == 1)
        #expect(CMTimeGetSeconds(player.currentPosition) == 600)
        #expect(player.phase == .playing)
    }

    @Test("a film AVKit can't decode stops on the error, on the one engine it opened with")
    func undecodableFilmShowsTheError() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(300), of: .seconds(170 * 60))

        world.streamFailsToDecode()

        try await world.until { player.phase == .failed(.playback(.decodeFailed)) }
        #expect(world.engines.count == 1)
    }

    @Test("choosing an external subtitle fetches it from the server and puts it on screen")
    func externalSubtitleIsFetchedAndRendered() async throws {
        let srt = "1\n00:00:01,000 --> 00:00:04,000\nThe heat is on.\n"
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .streams("Heat", subtitles: [FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .srt(srt))])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(170 * 60))
        let english = try #require(player.availableSubtitleTracks.first)
        #expect(english.displayName == "English")

        await player.selectSubtitleTrack(english)

        try await world.until { player.subtitleRenderer != nil }
        #expect(player.selectedSubtitleTrack?.displayName == "English")
        #expect(player.sidecarSubtitleInfo?.format == .srt)
        #expect(player.sidecarSubtitleInfo?.byteCount == srt.utf8.count)
        #expect(player.loadingSubtitleTrackID == nil)
    }

    /// The server answers a subtitle request only once it has extracted the stream, and for an
    /// embedded track that reads the whole file, sending nothing meanwhile. The request ends the
    /// way `URLSession` ends one that waited too long.
    @Test("a subtitle the server is still preparing puts the previous one back, and picking it again once ready puts it on screen")
    func subtitleStillPreparingRevertsThenLandsOnRepick() async throws {
        let english = "1\n00:00:01,000 --> 00:00:04,000\nThe heat is on.\n"
        let french = "1\n00:00:01,000 --> 00:00:04,000\nLa chaleur monte, vraiment.\n"
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .streams("Heat", by: .transcode, subtitles: [
                FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .srt(english)),
                FakeJellyfinServer.SubtitleTrack(language: "fre", title: "French", .srt(french)),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(170 * 60))
        let englishRow = try #require(player.availableSubtitleTracks.first { $0.displayName == "English" })
        let frenchRow = try #require(player.availableSubtitleTracks.first { $0.displayName == "French" })
        await player.selectSubtitleTrack(englishRow)
        try await world.until { player.subtitleRenderer != nil }
        den.holdResponses(to: .subtitles)

        player.armSubtitleFetchIndicator(for: frenchRow)
        await player.selectSubtitleTrack(frenchRow)
        try await world.until { den.heldResponseCount == 1 }
        den.timeOutHeldResponses()

        try await world.until { player.selectedSubtitleTrack == englishRow && player.subtitleRenderer != nil }
        #expect(player.subtitleFetchFailureTick == 1)
        #expect(player.sidecarSubtitleInfo?.byteCount == english.utf8.count)
        #expect(player.loadingSubtitleTrackID == nil)

        den.releaseResponses()
        player.armSubtitleFetchIndicator(for: frenchRow)
        await player.selectSubtitleTrack(frenchRow)

        try await world.until { player.sidecarSubtitleInfo?.byteCount == french.utf8.count }
        #expect(player.selectedSubtitleTrack == frenchRow)
        #expect(player.loadingSubtitleTrackID == nil)
        #expect(player.subtitleFetchFailureTick == 1)
    }

    nonisolated static let heatLine = "1\n00:00:01,000 --> 00:00:04,000\nThe heat is on.\n"

    /// Heat with English and French text tracks on a transcode, for a user whose remembered
    /// subtitle language is English: English is on screen when the player opens.
    private func openHeatWithEnglishShowing(
        french frenchContent: FakeJellyfinServer.SubtitleTrack.Content = .srt(PlayerScenarios.heatLine)
    ) async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel, french: SubtitleTrack) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .streams("Heat", by: .transcode, subtitles: [
                FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .srt(Self.heatLine)),
                FakeJellyfinServer.SubtitleTrack(language: "fra", title: "French", frenchContent),
            ])
            .subtitleLanguage("eng", for: "ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: try await world.session(on: den))
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(170 * 60))
        try await world.until { player.selectedSubtitleTrack?.displayName == "English" && player.subtitleRenderer != nil }
        let french = try #require(player.availableSubtitleTracks.first { $0.displayName == "French" })
        return (den, world, player, french)
    }

    @Test("a subtitle pick that times out leaves the remembered language as it was")
    func timedOutSubtitlePickKeepsThePreference() async throws {
        let (den, world, player, french) = try await openHeatWithEnglishShowing()
        den.holdResponses(to: .subtitles)

        await player.selectSubtitleTrack(french)
        try await world.until { den.heldResponseCount == 1 }
        den.timeOutHeldResponses()
        try await world.until { player.subtitleFetchFailureTick == 1 && player.subtitleRenderer != nil }

        #expect(den.subtitleLanguage(of: "ana") == "eng")
    }

    /// A script the server refuses is asked for again as WebVTT. One it is still extracting is
    /// not: the second request would wait on the same work.
    @Test("an authored subtitle the server is still preparing is given up on, not asked for again in another format")
    func authoredSubtitleStillPreparingIsNotAskedForTwice() async throws {
        let script = "[Script Info]\nScriptType: v4.00+\n\n[Events]\n"
            + "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
            + "Dialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,La chaleur monte.\n"
        let (den, world, player, french) = try await openHeatWithEnglishShowing(french: .ass(script))
        den.holdResponses(to: .subtitles)

        await player.selectSubtitleTrack(french)
        try await world.until { den.heldResponseCount == 1 }
        den.timeOutHeldResponses()

        try await world.until { player.subtitleFetchFailureTick == 1 && player.subtitleRenderer != nil }
        #expect(player.selectedSubtitleTrack?.displayName == "English")
        #expect(den.heldResponseCount == 0)
    }

    @Test("closing the player while a subtitle pick is fetching leaves the remembered language as it was")
    func closingMidFetchKeepsThePreference() async throws {
        let (den, world, player, french) = try await openHeatWithEnglishShowing()
        den.holdResponses(to: .subtitles)

        await player.selectSubtitleTrack(french)
        try await world.until { den.heldResponseCount == 1 }
        await world.closePlayer()
        den.releaseResponses()
        try await settleWrites()

        #expect(den.subtitleLanguage(of: "ana") == "eng")
    }

    @Test("a subtitle that arrives but can't be drawn puts the previous one back and isn't remembered")
    func undrawableSubtitleRollsBack() async throws {
        let (den, world, player, french) = try await openHeatWithEnglishShowing(french: .garbledSRT)

        await player.selectSubtitleTrack(french)

        try await world.until { player.subtitleFetchFailureTick == 1 }
        try await world.until { player.selectedSubtitleTrack?.displayName == "English" && player.subtitleRenderer != nil }
        try await settleWrites()
        #expect(den.subtitleLanguage(of: "ana") == "eng")
    }

    /// Jellyfin's default and the user's pick are both still being extracted when they time out. The
    /// default never reached the screen, so there is nothing to go back to: the selection ends at
    /// Off, said once, and the player stops asking.
    @Test("a default and a pick that both time out end at Off, once, and stop asking the server")
    func unlandedDefaultAndPickEndAtOff() async throws {
        let line = "1\n00:00:01,000 --> 00:00:04,000\nThe heat is on.\n"
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .streams("Heat", by: .transcode, subtitles: [
                FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .srt(line)),
                FakeJellyfinServer.SubtitleTrack(language: "fra", title: "French", .srt(line)),
            ])
            .subtitleLanguage("eng", for: "ana")
        den.holdResponses(to: .subtitles)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: try await world.session(on: den))
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(170 * 60))
        try await world.until { player.selectedSubtitleTrack?.displayName == "English" && den.heldResponseCount == 1 }
        let french = try #require(player.availableSubtitleTracks.first { $0.displayName == "French" })

        await player.selectSubtitleTrack(french)
        try await world.until { den.heldResponseCount == 2 }
        den.timeOutHeldResponses()

        try await world.until { player.subtitleFetchFailureTick == 1 }
        #expect(player.selectedSubtitleTrack == nil)
        // A restore that kept retrying would ask again, and tick again when that timed out too.
        try await settleWrites()
        #expect(den.heldResponseCount == 0)
        den.timeOutHeldResponses()
        try await settleWrites()
        #expect(player.subtitleFetchFailureTick == 1)
        #expect(player.selectedSubtitleTrack == nil)
        #expect(player.subtitleRenderer == nil)
    }

    /// Remembering a pick is a fire-and-forget write; one sent at the wrong moment arrives a beat
    /// later. Waiting this out is what lets "the preference didn't change" mean something.
    private func settleWrites() async throws {
        try await Task.sleep(for: .seconds(0.5))
    }

    @Test("a subtitle pick that lands becomes the remembered language")
    func landedSubtitlePickIsRemembered() async throws {
        let (den, world, player, french) = try await openHeatWithEnglishShowing()

        await player.selectSubtitleTrack(french)

        // Polled: the server's stored configuration isn't observable.
        try await world.until { () async -> Bool in den.subtitleLanguage(of: "ana") == "fra" }
        #expect(player.selectedSubtitleTrack == french)
    }

    @Test("leaving a burned-in subtitle for Off asks the server for a fresh stream without it")
    func leavingABurnInReresolvesTheStream() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, subtitles: [
                FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .image),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Ran")), in: session)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        let burnIn = try #require(player.availableSubtitleTracks.first)
        #expect(burnIn.isBurnedIn)

        await player.selectSubtitleTrack(burnIn)
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        #expect(player.selectedSubtitleTrack == burnIn)

        await player.selectSubtitleTrack(nil)

        #expect(den.playbackRequests.map(\.subtitleStreamIndex) == [nil, 2, -1])
        #expect(den.playbackRequests.last?.startSeconds == 600)
        #expect(player.selectedSubtitleTrack == nil)
    }

    @Test("an AV1 MP4 on the share plays direct where AVPlayer plays AV1, and goes to the bridge where it does not",
          arguments: [true, false])
    func smbAV1FilmFollowsTheDevicesAV1Support(deviceDecodesAV1: Bool) async throws {
        let avPlayer = AVPlayerSupport(
            containers: [.mp4, .mov, .hls],
            videoCodecs: deviceDecodesAV1 ? [.h264, .hevc, .av1] : [.h264, .hevc],
            audioCodecs: [.aac, .ac3, .eac3]
        )
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")], avPlayer: avPlayer)
        try await world.playSMBFilm(named: "Dune.mp4", contents: ISOBMFFFixtures.mp4(traks: [
            ISOBMFFFixtures.trak(stsdEntries: ["av01"], handler: "vide"),
            ISOBMFFFixtures.trak(stsdEntries: ["mp4a"], handler: "soun"),
        ]))

        if deviceDecodesAV1 {
            try await world.openPlayer()
            #expect(world.engine.loadedAssets.last?.url.lastPathComponent == "Dune.mp4")
        } else {
            // The file's boxes name AV1 and hold no samples, so the bridge opens it and refuses it.
            let player = try await world.openPlayerToItsError()
            guard case .failed(.playback(.unsupportedFormat(let reason?))) = player.phase else {
                Issue.record("phase \(player.phase)")
                return
            }
            #expect(reason.hasPrefix("unreadable:"))
            #expect(world.engines.count == 0)
        }
    }

    @Test("an SMB film's position survives a relaunch, and playing it again resumes there")
    func smbResumeSurvivesARelaunch() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        let player = try await world.openPlayer()
        #expect(player.title == "Heat")
        #expect(world.engine.loadedAssets.last?.startTime == nil)
        try await world.streamIsReady(duration: .seconds(7200))
        try await world.streamPlays(at: .seconds(1800), of: .seconds(7200))
        await world.closePlayer()

        await world.relaunch()
        try await world.playSMBFilm()
        try await world.openPlayer()

        #expect(world.engine.loadedAssets.last?.startTime == .seconds(1800))
    }
}
