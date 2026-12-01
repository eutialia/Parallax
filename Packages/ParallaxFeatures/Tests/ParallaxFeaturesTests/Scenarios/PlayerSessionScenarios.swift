import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

@MainActor
@Suite("Player session", .timeLimit(.minutes(1)))
struct PlayerSessionScenarios {
    private static let ranRuntime = Duration.seconds(162 * 60)

    private func openRan() async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English"),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        return (den, world, try await world.openPlayer())
    }

    private func heatWorld() async throws -> (FakeJellyfinServer, AppWorld) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        return (den, try await AppWorld.launch(signedIn: [(den, "ana")]))
    }

    @Test("the startup time is the first frame's, a later frame leaves it, and a reload times its own first frame")
    func startupTimeMeasuresEachStreamsFirstFrame() async throws {
        let (_, world, player) = try await openRan()
        #expect(player.startupMillis == nil)

        world.clock.advance(by: .milliseconds(500))
        try await world.streamPlays(at: .seconds(600), of: Self.ranRuntime)
        #expect(player.startupMillis == 500)
        world.clock.advance(by: .seconds(1))
        try await world.streamPauses(at: .seconds(601), of: Self.ranRuntime)
        try await world.streamPlays(at: .seconds(601), of: Self.ranRuntime)
        #expect(player.startupMillis == 500)

        await player.selectAudioTrack(try #require(player.availableAudioTracks.last))
        #expect(player.startupMillis == nil)
        world.clock.advance(by: .milliseconds(300))
        try await world.streamPlays(at: .seconds(601), of: Self.ranRuntime)
        #expect(player.startupMillis == 300)
    }

    @Test("a stream that knows its length can be scrubbed, and one that does not still plays and pauses",
          arguments: [true, false])
    func onlyAKnownLengthIsScrubbable(knowsItsLength: Bool) async throws {
        let (den, world) = try await heatWorld()
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        let duration: CMTime = knowsItsLength ? .seconds(10200) : .indefinite

        world.engine.push(.ready(duration: duration, tracks: .empty))
        world.engine.push(.playing(10, duration: duration))
        try await world.engine.settle()

        #expect(player.phase == .playing)
        #expect(player.acceptsPlaybackCommands)
        #expect(player.hasKnownDuration == knowsItsLength)
        player.togglePlayPause()
        try await world.until { !world.engine.isPlayingNow }
    }

    @Test("an audio session the system refuses shows its own error, and nothing is asked of the server or the engine")
    func refusedAudioSessionShowsItsOwnError() async throws {
        let (den, world) = try await heatWorld()
        world.audioSession.refuseActivation()
        try await world.play("Heat", on: den)

        let player = try await world.openPlayerToItsError()

        #expect(player.phase == .failed(.playback(.audioSessionFailed)))
        #expect(den.playbackRequests.isEmpty)
        #expect(world.engines.count == 0)
    }

    @Test("a title the server no longer knows shows an error, and no stream is asked for and no audio is started")
    func unknownTitleFailsBeforeAnyStream() async throws {
        let (den, world) = try await heatWorld()
        try await world.play("Thief", on: den)

        try await world.openPlayerToItsError()

        #expect(den.playbackRequests.isEmpty)
        #expect(world.engines.count == 0)
        #expect(world.audioSession.calls.isEmpty)
    }

    @Test("a stream that fails stops playing and says why in the user's terms", arguments: [
        (PlaybackError.assetNotPlayable, PlaybackFailure.decodeFailed),
        (.loadTimedOut, .startupTimedOut),
        (.networkStalled, .resourceUnavailable),
        (.unknown("AVFoundationErrorDomain -11800"), .decodeFailed),
    ])
    func failedStreamSaysWhy(failure: PlaybackError, shown: PlaybackFailure) async throws {
        let (_, world, player) = try await openRan()
        try await world.streamPlays(at: .seconds(10), of: Self.ranRuntime)
        #expect(player.isPlaying)

        world.engine.push(.failed(failure))

        try await world.until { player.phase == .failed(.playback(shown)) }
        #expect(!player.isPlaying)
        #expect(!player.desiredPlaying)
    }

    @Test("a film that plays to its end closes the player and reports its stop once")
    func endedFilmReportsItsStopOnce() async throws {
        let (den, world) = try await heatWorld()
        try await world.play("Heat", on: den)
        try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10190), of: .seconds(10200))
        try await world.until { den.playbackReports.count == 1 }

        world.streamEnds()
        try await world.until { den.playbackReports.count == 2 }
        await world.closePlayer()

        #expect(den.playbackReports == [
            FakeJellyfinServer.PlaybackReport(.started, "Heat", at: 10190),
            FakeJellyfinServer.PlaybackReport(.stopped, "Heat", at: 10190),
        ])
    }

    @Test("the video surface, Picture in Picture and AirPlay come once the stream has an engine, not while it is still being asked for")
    func routesAreOfferedOnceThereIsAnEngine() async throws {
        let (den, world) = try await heatWorld()
        try await world.play("Heat", on: den)
        den.holdResponses(to: .playbackInfo)
        let opening = Task { try await world.openPlayer() }
        try await world.until { den.heldResponseCount == 1 }

        let loading = try #require(world.player)
        #expect(loading.engine == nil)
        #expect(!loading.isPiPAvailable)
        #expect(!loading.isVideoAirPlayAvailable)

        den.releaseResponses()
        let player = try await opening.value
        #expect(player.engine === world.engine)
        #expect(player.isPiPAvailable)
        #expect(player.isVideoAirPlayAvailable)
    }
}
