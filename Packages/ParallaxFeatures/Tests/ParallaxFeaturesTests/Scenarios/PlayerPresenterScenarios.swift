import CoreMedia
import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

@MainActor
@Suite("Player opening and closing", .timeLimit(.minutes(1)))
struct PlayerPresenterScenarios {
    private static let runtime = Duration.seconds(170 * 60)

    @Test("a dismissal from outside the player freezes its frame and pauses it before the slide-out starts")
    func aDismissalFromOutsideFencesThePlayerFirst() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        let presentedAtFreeze = Ledger<Bool>()
        player.freezeSurfaceAction = { presentedAtFreeze.entries.append(world.app.playback.request != nil) }
        let mark = world.engine.calls.count

        try await world.closesPlayer()

        #expect(presentedAtFreeze.entries == [true])
        #expect(Array(world.engine.calls.dropFirst(mark)) == ["pause", "teardown"])
    }

    @Test("the close button's fence, the dismissal it makes and the tvOS cover's own dismissal behind it pause the player once")
    func everyDismissalOfOnePlayerPausesItOnce() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        let mark = world.engine.calls.count

        player.beginExit()
        world.app.playback.dismiss()
        world.app.playback.dismiss()
        try await world.closesPlayer()

        #expect(Array(world.engine.calls.dropFirst(mark)) == ["pause", "teardown"])
        #expect(den.playbackReports.filter { $0.kind == .stopped }.count == 1)
    }

    @Test("a film tapped while another one plays opens nothing, then or after the player closes")
    func aTapWhileAFilmPlaysIsDropped() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .movie("Ran", in: "Films", minutes: 162)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        let shown = try #require(world.app.playback.request?.id)

        try await world.play("Ran", on: den)

        #expect(world.app.playback.request?.id == shown)
        #expect(player.title == "Heat")
        try await world.closePlayerAndSlideOut()
        #expect(world.app.playback.request == nil)
        #expect(den.playbackRequests.map(\.item) == ["Heat"])
    }

    @Test("films picked while a closed player slides out wait for it to go, and the last pick opens")
    func picksDuringTheSlideOutOpenTheLast() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .movie("Ran", in: "Films", minutes: 162)
            .movie("Alien", in: "Films", minutes: 117)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        try await world.openPlayer()
        try await world.closesPlayer()

        try await world.play("Ran", on: den)
        try await world.play("Alien", on: den)

        #expect(world.app.playback.request == nil)
        #expect(world.app.playback.isPlayerPresent)
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        try await world.until { world.app.playback.request != nil }
        #expect(world.playRequest?.item == den.itemID(of: "Alien"))
        try await world.openPlayer()
        #expect(den.playbackRequests.map(\.item) == ["Heat", "Alien"])
    }

    /// The player view stays mounted for the slide-out, so the start is still running when its
    /// PlaybackInfo answers.
    @Test("a player dismissed while the server works out how to stream the film never builds an engine")
    func aDismissalDuringPlaybackInfoNeverBuildsAnEngine() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        den.holdResponses(to: .playbackInfo)
        try await world.play("Heat", on: den)
        let request = try #require(world.app.playback.request)
        let app = world.app
        let mounted = Task { await app.runPlayer(for: request) { _ in } }
        defer { mounted.cancel() }
        try await world.until { den.heldResponseCount == 1 }

        world.app.playback.dismiss()
        den.releaseResponses()

        try await world.until { () async in world.audioSession.calls == [.activate, .deactivate] }
        #expect(world.engines.count == 0)
        mounted.cancel()
        try await world.ends(mounted)
        #expect(world.engines.count == 0)
    }

    @Test("closing a player while its retry is tearing the failed stream down tears it down once and never retries")
    func closingDuringARetrysTeardownEndsItOnce() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        try await world.until { den.playbackReports.count == 1 }
        world.streamFailsToDecode()
        try await world.until { player.phase == .failed(.playback(.decodeFailed)) }
        let failed = world.engine
        failed.hold(.teardown)
        let retrying = Task { await player.retry() }
        await waitUntil("the retry never reached the engine's teardown") { failed.hasParked(.teardown) }

        let closing = world.dismissPlayer()
        failed.release(.teardown)
        try await world.ends(closing)
        try await world.ends(retrying)

        #expect(failed.calls.filter { $0 == "teardown" }.count == 1)
        #expect(world.engines.count == 1)
        #expect(den.playbackRequests.count == 1)
        #expect(den.playbackReports.filter { $0.kind == .stopped }.count == 1)
        #expect(world.audioSession.calls == [.activate, .deactivate])
    }

    @Test("an episode whose open fails while a skip to the next one is tearing it down shows no error")
    func aStartFailingUnderTheNextEpisodesTeardownStaysQuiet() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let request = try #require(world.app.playback.request)
        den.holdResponses(to: .playbackInfo)
        let shown = ShownPlayer()
        let app = world.app
        let mounted = Task { await app.runPlayer(for: request) { shown.player = $0 } }
        defer { mounted.cancel() }
        try await world.until { den.heldResponseCount == 1 && shown.player?.nextEpisode?.name == "Severance S1E2" }
        let player = try #require(shown.player)
        world.audioSession.deactivation.arm()

        let skipping = Task { await player.playNextEpisode() }
        await waitUntil("the skip's teardown never reached the audio session") { world.audioSession.deactivation.parkedCount == 1 }
        den.timeOutHeldResponses()
        await waitUntil("the first episode's open never failed") { world.audioSession.deactivation.parkedCount == 2 }

        #expect(player.phase == .loading)
        world.audioSession.deactivation.open()
        den.releaseResponses()
        try await world.ends(skipping)
        #expect(player.title == "2. Severance S1E2")
    }
}

@MainActor
private final class Ledger<Entry> {
    var entries: [Entry] = []
}
