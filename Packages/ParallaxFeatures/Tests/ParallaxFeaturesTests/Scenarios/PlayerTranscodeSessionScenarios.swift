import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// The server-side job behind a transcode: its keepalive pings, the kill of its encode, its stop
/// report, and the delivery the debug overlay reads back from `/Sessions`.
@MainActor
@Suite("Player transcode session", .timeLimit(.minutes(1)))
struct PlayerTranscodeSessionScenarios {
    private static let runtime = Duration.seconds(162 * 60)
    private static let keepalive = Duration.seconds(30)

    private func ranServer() -> FakeJellyfinServer {
        FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English"),
            ])
    }

    private func openRan(on den: FakeJellyfinServer) async throws -> (AppWorld, PlayerViewModel) {
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        return (world, try await world.openPlayer())
    }

    private func english(of player: PlayerViewModel) throws -> AudioTrack {
        try #require(player.availableAudioTracks.last)
    }

    @Test("switching audio kills the old encode before asking for the new stream, and closes the old session first")
    func audioSwitchKillsTheOldEncodeFirst() async throws {
        let den = ranServer()
        let (world, player) = try await openRan(on: den)
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        try await world.until { den.playbackReports.count == 1 }
        den.holdResponses(to: .encodingKills)

        let english = try english(of: player)
        let switching = Task { await player.selectAudioTrack(english) }
        try await world.until { den.heldResponseCount == 1 }
        #expect(den.playbackRequests.count == 1, "the replacement was asked for while the old encode still ran")
        den.releaseResponses()
        await switching.value

        #expect(den.encodingKills == ["play-session-1"])
        #expect(den.playbackReports == [
            FakeJellyfinServer.PlaybackReport(.started, "Ran", at: 600),
            FakeJellyfinServer.PlaybackReport(.stopped, "Ran", at: 600),
        ])
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        try await world.until { den.playbackReports.count == 3 }
        #expect(den.playbackReports.last == FakeJellyfinServer.PlaybackReport(.started, "Ran", at: 600))
    }

    @Test("a transcode pings its play session every 30 seconds, and stops once the player closes")
    func transcodeKeepsItsJobAlive() async throws {
        let den = ranServer()
        let (world, _) = try await openRan(on: den)

        try await world.clock.waitForSleep(dueIn: Self.keepalive)
        world.clock.advance(by: Self.keepalive)
        try await world.until { den.pings == ["play-session-1"] }
        try await world.clock.waitForSleep(dueIn: Self.keepalive)
        world.clock.advance(by: Self.keepalive)
        try await world.until { den.pings == ["play-session-1", "play-session-1"] }

        await world.closePlayer()
        #expect(!world.clock.pendingSleeps.contains(Self.keepalive))
    }

    @Test("a direct play has no job on the server, so nothing pings it")
    func directPlaySendsNoKeepalive() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10), of: .seconds(10200))

        #expect(!world.clock.pendingSleeps.contains(Self.keepalive))
        #expect(den.pings.isEmpty)
    }

    @Test("a transcode that fails kills its encode once and stops pinging, and closing the player kills nothing more")
    func failedTranscodeKillsItsEncodeOnce() async throws {
        let den = ranServer()
        let (world, player) = try await openRan(on: den)
        try await world.streamPlays(at: .seconds(10), of: Self.runtime)

        world.streamFailsToDecode()

        try await world.until { den.encodingKills == ["play-session-1"] }
        #expect(player.phase == .failed(.playback(.decodeFailed)))
        #expect(!world.clock.pendingSleeps.contains(Self.keepalive))
        await world.closePlayer()
        #expect(den.encodingKills == ["play-session-1"])
    }

    @Test("an audio switch whose new stream the server refuses plays on in the old session, which reopens and closes without a second kill")
    func refusedSwitchKillsTheEncodeOnce() async throws {
        let den = ranServer()
        let (world, player) = try await openRan(on: den)
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        try await world.until { den.playbackReports.count == 1 }
        den.failNextPlaybackInfo()

        await player.selectAudioTrack(try english(of: player))
        #expect(player.phase == .playing)
        try await world.streamPlays(at: .seconds(605), of: Self.runtime)
        await world.closePlayer()

        #expect(den.encodingKills == ["play-session-1"])
        #expect(den.playbackReports == [
            FakeJellyfinServer.PlaybackReport(.started, "Ran", at: 600),
            FakeJellyfinServer.PlaybackReport(.stopped, "Ran", at: 600),
            FakeJellyfinServer.PlaybackReport(.started, "Ran", at: 605),
            FakeJellyfinServer.PlaybackReport(.stopped, "Ran", at: 605),
        ])
    }

    @Test("the session an audio switch killed is never pinged while the new stream is asked for, and the new session is")
    func killedSessionIsNotPingedDuringTheSwitch() async throws {
        let den = ranServer()
        let (world, player) = try await openRan(on: den)
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        try await world.clock.waitForSleep(dueIn: Self.keepalive)
        world.clock.advance(by: .seconds(20))
        den.holdResponses(to: .playbackInfo)

        let english = try english(of: player)
        let switching = Task { await player.selectAudioTrack(english) }
        try await world.until { den.heldResponseCount == 1 }
        // The killed session's ping falls due here, inside the switch's 15 s wait for the server.
        world.clock.advance(by: .seconds(10))
        den.releaseResponses()
        await switching.value

        try await world.clock.waitForSleep(dueIn: Self.keepalive)
        world.clock.advance(by: Self.keepalive)
        try await world.until { !den.pings.isEmpty }
        #expect(den.pings == ["play-session-2"])
    }

    @Test("a transcode whose view goes away without a dismissal still kills its encode and reports its stop")
    func viewGoingAwayStillKillsTheEncode() async throws {
        let den = ranServer()
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let request = try #require(world.app.playback.request)
        let app = world.app
        let mounted = Task { await app.runPlayer(for: request) { _ in } }
        world.playerSlidesIn()
        try await world.until { world.engines.count == 1 && world.engine.calls.contains("play") }
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)

        mounted.cancel()
        await mounted.value

        #expect(den.encodingKills == ["play-session-1"])
        #expect(den.playbackReports.last == FakeJellyfinServer.PlaybackReport(.stopped, "Ran", at: 600))
    }

    @Test("a server that never reports the transcode job leaves the delivery unknown once the probe gives up")
    func deliveryProbeGivesUp() async throws {
        let den = ranServer()
        let (world, player) = try await openRan(on: den)
        try await world.streamPlays(at: .seconds(10), of: Self.runtime)

        for wait in [Duration.seconds(2), .seconds(5)] {
            #expect(!player.deliveryProbeExhausted)
            try await world.clock.waitForSleep(dueIn: wait)
            world.clock.advance(by: wait)
        }

        try await world.until { player.deliveryProbeExhausted }
        #expect(player.transcodeDelivery == nil)
    }

    @Test("an audio switch drops the old stream's delivery and reads the new job's")
    func audioSwitchRereadsTheDelivery() async throws {
        let den = ranServer()
        den.transcodeJob(of: "Ran", .init(copiesVideo: true, copiesAudio: false))
        let (world, player) = try await openRan(on: den)
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        try await world.clock.waitForSleep(dueIn: .seconds(2))
        world.clock.advance(by: .seconds(2))
        try await world.until { player.transcodeDelivery?.isVideoDirect == true }
        den.transcodeJob(of: "Ran", .init(copiesVideo: false, copiesAudio: false))

        await player.selectAudioTrack(try english(of: player))
        #expect(player.transcodeDelivery == nil)
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        try await world.clock.waitForSleep(dueIn: .seconds(2))
        world.clock.advance(by: .seconds(2))

        try await world.until { player.transcodeDelivery?.isVideoDirect == false }
    }
}
