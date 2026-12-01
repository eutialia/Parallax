import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// What the user does while a transcode reloads for an audio pick. A reload takes seconds and
/// the controls stay live through it: the transport, a seek and further picks all wait for it,
/// the newest pick wins, and a reload that never lands puts back what played before the first
/// pick of the run.
@MainActor
@Suite("Audio picks and the transport during a reload", .timeLimit(.minutes(1)))
struct PlayerReloadQueueScenarios {
    private typealias Served = FakeJellyfinServer.AudioTrack
    private typealias Track = FakeJellyfinServer.SubtitleTrack

    private static let runtime = Duration.seconds(162 * 60)
    private static let episodeRuntime = Duration.seconds(50 * 60)
    private static let ranAudio = [
        Served(language: "jpn", title: "Japanese"),
        Served(language: "eng", title: "English"),
        Served(language: "deu", title: "German"),
    ]

    /// Ran by transcode, opened and not yet playing: Japanese, English and German audio, a
    /// French text subtitle and an English picture subtitle.
    private func launchRan() async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: Self.ranAudio, subtitles: [
                Track(language: "fra", title: "French", .srt("1\n00:00:01,000 --> 00:00:04,000\nLe château brûle.\n")),
                Track(language: "eng", title: "English", .image, isEmbedded: true),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        return (den, world, player)
    }

    /// `launchRan`, ten minutes in and playing.
    private func openRan() async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel) {
        let (den, world, player) = try await launchRan()
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        return (den, world, player)
    }

    private func audio(_ name: String, of player: PlayerViewModel) throws -> AudioTrack {
        try #require(player.availableAudioTracks.first { $0.displayName == name })
    }

    private func subtitle(_ name: String, of player: PlayerViewModel) throws -> SubtitleTrack {
        try #require(player.availableSubtitleTracks.first { $0.displayName == name })
    }

    /// Starts `pick` with the server slow to open the stream it asks for, and returns once that
    /// request is waiting on the server.
    private func reloading(
        _ den: FakeJellyfinServer, _ world: AppWorld, _ pick: @escaping @MainActor () async -> Void
    ) async throws -> Task<Void, Never> {
        den.holdResponses(to: .playbackInfo)
        let picking = Task { await pick() }
        try await world.until { den.heldResponseCount == 1 }
        return picking
    }

    /// Answers the reload the server is holding and waits until the one queued behind it is
    /// waiting on the server in turn.
    private func landTheFirstReload(_ den: FakeJellyfinServer, _ world: AppWorld) async throws {
        den.answerHeldResponses()
        try await world.until { den.heldResponseCount == 1 && den.playbackRequests.count == 2 }
    }

    // MARK: - The transport

    @Test("a pause made before or during an audio switch holds once the new stream is in", arguments: [false, true])
    func aPauseHoldsThroughAnAudioSwitch(pausedDuringTheSwitch: Bool) async throws {
        let (den, world, player) = try await openRan()
        let english = try audio("English", of: player)
        if !pausedDuringTheSwitch { player.togglePlayPause() }
        let switching = try await reloading(den, world) { await player.selectAudioTrack(english) }
        if pausedDuringTheSwitch { player.togglePlayPause() }

        den.releaseResponses()
        await switching.value

        #expect(!player.desiredPlaying)
        try await world.until { !world.engine.isPlayingNow }
    }

    @Test("a play pressed while an audio switch waits on the server restarts no old audio under the cover, and the new stream plays")
    func aPlayDuringASwitchWaitsForTheNewStream() async throws {
        let (den, world, player) = try await openRan()
        let english = try audio("English", of: player)
        player.togglePlayPause()
        let switching = try await reloading(den, world) { await player.selectAudioTrack(english) }
        player.togglePlayPause()

        den.releaseResponses()
        await switching.value

        let calls = world.engine.calls
        let reload = try #require(calls.lastIndex(of: "load"))
        #expect(calls[..<reload].filter { $0 == "play" }.count == 1)
        #expect(player.desiredPlaying)
        try await world.until { world.engine.isPlayingNow }
    }

    @Test("a pause made while a subtitle switch puts its subtitle on screen holds once the switch is done")
    func aPauseDuringTheSettleHolds() async throws {
        let (_, world, player) = try await openRan()
        await player.selectSubtitleTrack(try subtitle("English", of: player))
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        let french = try subtitle("French", of: player)
        world.engine.hold(.subtitleTrack)
        let picking = Task { await player.selectSubtitleTrack(french) }
        try await world.until { () async -> Bool in world.engine.hasParked(.subtitleTrack) }

        player.togglePlayPause()
        world.engine.release(.subtitleTrack)
        await picking.value

        #expect(!player.desiredPlaying)
        try await world.until { !world.engine.isPlayingNow }
    }

    @Test("a pause made during an audio switch the server refuses is not undone when the old stream comes back")
    func aPauseDuringARefusedSwitchHolds() async throws {
        let (den, world, player) = try await openRan()
        let english = try audio("English", of: player)
        let switching = try await reloading(den, world) { await player.selectAudioTrack(english) }
        player.togglePlayPause()
        let pausedAt = world.engine.calls.count

        den.failNextPlaybackInfo()
        den.releaseResponses()
        await switching.value

        #expect(player.trackSwitchFailure?.requested == .audio(english))
        #expect(!player.desiredPlaying)
        #expect(!world.engine.calls.dropFirst(pausedAt).contains("play"))
    }

    @Test("a seek made while paused during an audio switch the server refuses is taken by the old stream, and the bar and the lock screen stay on it")
    func aSeekDuringARefusedSwitchGoesToTheOldStream() async throws {
        let (den, world, player) = try await openRan()
        player.togglePlayPause()
        let english = try audio("English", of: player)
        let switching = try await reloading(den, world) { await player.selectAudioTrack(english) }
        await player.commitSeek(to: .seconds(3000))
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000)

        den.failNextPlaybackInfo()
        den.releaseResponses()
        await switching.value

        #expect(player.trackSwitchFailure?.requested == .audio(english))
        #expect(world.engine.calls.filter { $0.hasPrefix("seek(") } == ["seek(3000.0)"])
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000)
        #expect(world.nowPlaying.shown?.position == 3000)
        #expect(!player.desiredPlaying)
        try await world.streamPlays(at: .seconds(3000), of: Self.runtime)
        #expect(player.flight == nil)
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000)
    }

    @Test("a seek the engine took before an audio switch the server refuses keeps the bar and the lock screen on its target until it lands")
    func aSeekTakenBeforeARefusedSwitchStands() async throws {
        let (den, world, player) = try await openRan()
        world.engine.landsSeeks = false
        await player.commitSeek(to: .seconds(3000))
        #expect(world.engine.calls.contains("seek(3000.0)"))
        let english = try audio("English", of: player)
        let switching = try await reloading(den, world) { await player.selectAudioTrack(english) }

        den.failNextPlaybackInfo()
        den.releaseResponses()
        await switching.value

        #expect(player.trackSwitchFailure?.requested == .audio(english))
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000)
        #expect(world.nowPlaying.shown?.position == 3000)
        #expect(player.flight.map { CMTimeGetSeconds($0.requested) } == 3000)
        try await world.streamPlays(at: .seconds(3000), of: Self.runtime)
        #expect(player.flight == nil)
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000)
    }

    @Test("the controls take no commands while the film first opens, and take them from its first frame through an audio switch up to the new stream's first frame")
    func controlsStayLiveThroughAReload() async throws {
        let (den, world, player) = try await launchRan()
        #expect(!player.acceptsPlaybackCommands)
        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        #expect(player.acceptsPlaybackCommands)
        let english = try audio("English", of: player)

        let switching = try await reloading(den, world) { await player.selectAudioTrack(english) }
        #expect(player.isMidSessionReload)
        #expect(player.acceptsPlaybackCommands)
        den.releaseResponses()
        await switching.value
        #expect(player.phase == .loading)
        #expect(player.isMidSessionReload)
        #expect(player.acceptsPlaybackCommands)

        try await world.streamPlays(at: .seconds(600), of: Self.runtime)
        #expect(!player.isMidSessionReload)
        #expect(player.acceptsPlaybackCommands)
    }

    // MARK: - Picks that wait for a reload

    @Test("audio and a seek picked during a subtitle switch own the menu and the caption through the reload that carries them")
    func queuedPicksOwnTheMenuThroughTheNextReload() async throws {
        let (den, world, player) = try await openRan()
        let english = try audio("English", of: player)
        let picture = try subtitle("English", of: player)
        let picking = try await reloading(den, world) { await player.selectSubtitleTrack(picture) }
        await player.commitSeek(to: .seconds(3000))
        await player.selectAudioTrack(english)
        #expect(player.loaderTitle == PlayerViewModel.LoaderCaption.switchingSubtitles)

        try await landTheFirstReload(den, world)

        #expect(player.selectedAudioTrack == english)
        #expect(player.loaderTitle == PlayerViewModel.LoaderCaption.switchingAudio)
        #expect(player.loaderSubtitle == "English")
        den.releaseResponses()
        await picking.value
        #expect(den.playbackRequests.last?.startSeconds == 3000)
        #expect(den.playbackRequests.last?.audioStreamIndex == 2)
        #expect(player.selectedAudioTrack == english)
    }

    @Test("picking back the audio that is playing during a reload spends no reload going back to it")
    func pickingBackThePlayingAudioCostsNoReload() async throws {
        let (den, world, player) = try await openRan()
        let japanese = try audio("Japanese", of: player)
        let picture = try subtitle("English", of: player)
        let picking = try await reloading(den, world) { await player.selectSubtitleTrack(picture) }

        await player.selectAudioTrack(try audio("English", of: player))
        await player.selectAudioTrack(japanese)
        #expect(player.selectedAudioTrack == japanese)
        den.releaseResponses()
        await picking.value

        #expect(den.playbackRequests.map(\.audioStreamIndex) == [nil, 1])
        #expect(player.selectedAudioTrack == japanese)
    }

    @Test("a seek during an audio switch costs no reload of its own and reaches the engine only once the new stream is in, a transcode or the file", arguments: [false, true])
    func aSeekWaitsForTheSwitchedStream(answeredWithTheFile: Bool) async throws {
        let (den, world, player) = try await openRan()
        let english = try audio("English", of: player)
        let switching: Task<Void, Never>
        if answeredWithTheFile {
            den.streams("Ran", by: .directPlay, audio: Self.ranAudio)
            world.engine.hold(.load)
            switching = Task { await player.selectAudioTrack(english) }
            try await world.until { () async -> Bool in world.engine.hasParked(.load) }
        } else {
            switching = try await reloading(den, world) { await player.selectAudioTrack(english) }
        }

        await player.commitSeek(to: .seconds(3000))
        #expect(!world.engine.calls.contains { $0.hasPrefix("seek(") })
        if answeredWithTheFile { world.engine.release(.load) } else { den.releaseResponses() }
        await switching.value

        #expect(den.playbackRequests.count == 2)
        #expect(world.engines.count == 1)
        let calls = world.engine.calls
        let reload = try #require(calls.lastIndex(of: "load"))
        #expect(calls.filter { $0.hasPrefix("seek(") } == ["seek(3000.0)"])
        #expect(calls.lastIndex(of: "seek(3000.0)").map { $0 > reload } == true)
    }

    @Test("an audio pick during an audio switch the server answers with the file waits for it, and costs a reload of its own rather than an engine switch")
    func anAudioPickWaitsForAReloadThatCameBackAsTheFile() async throws {
        let (den, world, player) = try await openRan()
        let english = try audio("English", of: player)
        let german = try audio("German", of: player)
        den.streams("Ran", by: .directPlay, audio: Self.ranAudio)
        world.engine.hold(.load)
        let switching = Task { await player.selectAudioTrack(german) }
        try await world.until { () async -> Bool in world.engine.hasParked(.load) }

        await player.selectAudioTrack(english)
        #expect(player.selectedAudioTrack == english)
        world.engine.release(.load)
        await switching.value

        #expect(den.playbackRequests.map(\.audioStreamIndex) == [nil, 3, 2])
        #expect(!world.engine.calls.contains { $0.hasPrefix("setAudioTrack(") })
    }

    // MARK: - A run that never lands

    @Test("of two audio picks made during a reload only the newer one reloads, and when it fails the audio from before both comes back")
    func theNewestPickReloadsAndAFailureRestoresTheOldest() async throws {
        let (den, world, player) = try await openRan()
        let japanese = try audio("Japanese", of: player)
        let german = try audio("German", of: player)
        let picture = try subtitle("English", of: player)
        let picking = try await reloading(den, world) { await player.selectSubtitleTrack(picture) }
        await player.selectAudioTrack(try audio("English", of: player))
        await player.selectAudioTrack(german)

        try await landTheFirstReload(den, world)
        den.failNextPlaybackInfo()
        den.releaseResponses()
        await picking.value

        #expect(den.playbackRequests.map(\.audioStreamIndex) == [nil, 1, 3])
        #expect(player.selectedAudioTrack == japanese)
        #expect(player.trackSwitchFailure?.requested == .audio(german))
        #expect(player.trackSwitchFailure?.fallback == .audio(japanese))
    }

    @Test("an audio pick waiting behind a subtitle reload that fails puts the menu back on the playing audio, and can be picked again")
    func anAudioPickBehindAFailedReloadGetsItsLabelBack() async throws {
        let (den, world, player) = try await openRan()
        let japanese = try audio("Japanese", of: player)
        let english = try audio("English", of: player)
        let picture = try subtitle("English", of: player)
        let picking = try await reloading(den, world) { await player.selectSubtitleTrack(picture) }
        await player.selectAudioTrack(english)
        #expect(player.selectedAudioTrack == english)

        den.failNextPlaybackInfo()
        den.releaseResponses()
        await picking.value

        #expect(den.playbackRequests.count == 2)
        #expect(player.selectedAudioTrack == japanese)
        #expect(player.trackSwitchFailure?.requested == .subtitle(picture))
        await player.selectAudioTrack(english)
        #expect(den.playbackRequests.count == 3)
        #expect(player.selectedAudioTrack == english)
    }

    @Test("an audio switch that fails with another audio pick waiting puts back the audio from before the first pick, which can be picked again")
    func aFailedRunRestoresTheAudioFromBeforeIt() async throws {
        let (den, world, player) = try await openRan()
        let japanese = try audio("Japanese", of: player)
        let english = try audio("English", of: player)
        let switching = try await reloading(den, world) { await player.selectAudioTrack(english) }
        await player.selectAudioTrack(try audio("German", of: player))

        den.failNextPlaybackInfo()
        den.releaseResponses()
        await switching.value

        #expect(den.playbackRequests.count == 2)
        #expect(player.selectedAudioTrack == japanese)
        #expect(player.trackSwitchFailure?.requested == .audio(english))
        #expect(player.trackSwitchFailure?.fallback == .audio(japanese))
        await player.selectAudioTrack(english)
        #expect(den.playbackRequests.count == 3)
    }

    // MARK: - A reload cut off by the next episode

    /// Two episodes by transcode: the first in Japanese, English and German, the second in
    /// English alone, so anything of the first written into the second shows on its menu.
    private func openSeverance() async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .streams("Severance S1E1", by: .transcode, audio: Self.ranAudio)
            .streams("Severance S1E2", by: .transcode, audio: [Served(language: "eng", title: "English")])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: Self.episodeRuntime)
        try await world.until { player.nextEpisode?.name == "Severance S1E2" }
        return (den, world, player)
    }

    private func expectTheSecondEpisodeUntouched(
        _ player: PlayerViewModel, in world: AppWorld, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(world.engines.count == 2, sourceLocation: sourceLocation)
        #expect(world.engine.loadedAssets.count == 1, sourceLocation: sourceLocation)
        #expect(player.phase == .playing, sourceLocation: sourceLocation)
        #expect(!player.isMidSessionReload, sourceLocation: sourceLocation)
        #expect(player.availableAudioTracks.map(\.displayName) == ["English"], sourceLocation: sourceLocation)
        #expect(player.selectedAudioTrack?.displayName == "English", sourceLocation: sourceLocation)
    }

    @Test("an audio switch still waiting on the server when the next episode starts writes nothing into that episode")
    func aSwitchCutOffInItsNegotiationLeavesTheNextEpisodeAlone() async throws {
        let (den, world, player) = try await openSeverance()
        let german = try audio("German", of: player)
        den.holdResponses(to: .playbackInfoOf("Severance S1E1"))
        let switching = Task { await player.selectAudioTrack(german) }
        try await world.until { den.heldResponseCount == 1 }

        await player.playNextEpisode()
        try await world.streamPlays(at: .seconds(1), of: Self.episodeRuntime)
        den.releaseResponses()
        await switching.value

        #expect(den.playbackRequests.map(\.item) == ["Severance S1E1", "Severance S1E2", "Severance S1E1"])
        expectTheSecondEpisodeUntouched(player, in: world)
    }

    @Test("an audio switch still cutting the old audio when the next episode starts writes nothing into that episode")
    func aSwitchCutOffInItsPreludeLeavesTheNextEpisodeAlone() async throws {
        let (den, world, player) = try await openSeverance()
        let german = try audio("German", of: player)
        let outgoing = world.engine
        outgoing.hold(.pause)
        let switching = Task { await player.selectAudioTrack(german) }
        try await world.until { () async -> Bool in outgoing.hasParked(.pause) }

        await player.playNextEpisode()
        try await world.streamPlays(at: .seconds(1), of: Self.episodeRuntime)
        outgoing.release(.pause)
        await switching.value

        #expect(den.playbackRequests.map(\.item) == ["Severance S1E1", "Severance S1E2"])
        expectTheSecondEpisodeUntouched(player, in: world)
    }
}
