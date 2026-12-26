import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// Audio tracks as the player offers them. Played as the file, the engine finds the tracks and
/// switches between them itself; on a transcode the server lists them and a pick reloads the
/// stream around it.
@MainActor
@Suite("Audio tracks", .timeLimit(.minutes(1)))
struct PlayerAudioScenarios {
    private typealias Served = FakeJellyfinServer.AudioTrack

    fileprivate nonisolated static let english = AudioTrack(
        id: .avKitOption(0), displayName: "English", languageCode: "en", detailLabel: "AAC · Stereo")
    fileprivate nonisolated static let french = AudioTrack(
        id: .avKitOption(1), displayName: "French", languageCode: "fr", detailLabel: "AC3 · 5.1")
    fileprivate nonisolated static let trueHD = AudioTrack(
        id: .avKitOption(2), displayName: "English", languageCode: "en", detailLabel: "TrueHD · 7.1",
        isUnsupported: true)
    private static let heatTracks = [english, french, trueHD]
    private static let heatAudio = [
        Served(language: "eng", title: "English"),
        Served(language: "fra", title: "French", codec: "ac3", channels: 6),
        Served(language: "eng", title: "English", codec: "truehd", channels: 8),
    ]
    private static let heatRuntime = Duration.seconds(170 * 60)
    private static let ranRuntime = Duration.seconds(162 * 60)
    private static let duneRuntime = Duration.seconds(155 * 60)

    // MARK: - Played as the file

    /// Heat, played as the file, which the server lists `served` audio tracks for. With
    /// `language`, that is the audio language the user's account remembers.
    private func openHeat(
        serving served: [Served] = PlayerAudioScenarios.heatAudio, remembering language: String? = nil
    ) async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .streams("Heat", audio: served)
        if let language { den.audioSettings(language: language, for: "ana") }
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        return (den, world, player)
    }

    /// The engine opens the file, finds `found` in it with `picked` playing, and plays.
    private func engineFinds(
        _ found: [AudioTrack], playing picked: AudioTrack, in world: AppWorld, of runtime: Duration = PlayerAudioScenarios.heatRuntime
    ) async throws {
        try await world.streamIsReady(
            duration: runtime, tracks: TrackInventory(audio: found, subtitles: [], selectedAudioID: picked.id))
        try await world.streamPlays(at: .seconds(10), of: runtime)
    }

    /// The remembered language is the one the engine picked, so nothing steers it away.
    @Test("a film played as the file lists the audio tracks the engine finds in it, ticked on the one it plays")
    func directPlayMenuIsTheEnginesTracks() async throws {
        let (_, world, player) = try await openHeat(remembering: "fra")
        #expect(player.availableAudioTracks.isEmpty)

        try await engineFinds(Self.heatTracks, playing: Self.french, in: world)

        #expect(player.availableAudioTracks == Self.heatTracks)
        #expect(player.selectedAudioTrack == Self.french)
        #expect(world.engine.audioSwitches.isEmpty)
    }

    @Test("picking another audio track on a film played as the file switches it in the engine, opens no new stream, and remembers its language")
    func directPlayPickSwitchesInTheEngine() async throws {
        let (den, world, player) = try await openHeat()
        try await engineFinds(Self.heatTracks, playing: Self.english, in: world)

        await player.selectAudioTrack(Self.french)

        #expect(world.engine.selectedAudioTrackID == Self.french.id)
        #expect(player.selectedAudioTrack == Self.french)
        #expect(world.engines.count == 1)
        #expect(world.engine.loadedAssets.count == 1)
        #expect(den.playbackRequests.count == 1)
        try await world.until { () async -> Bool in den.audioLanguage(of: "ana") == "fra" }
    }

    @Test("an audio pick on a film played as the file stays ticked when the engine reports its tracks again late")
    func aLateInventoryKeepsThePick() async throws {
        let (_, world, player) = try await openHeat()
        try await engineFinds(Self.heatTracks, playing: Self.english, in: world)
        await player.selectAudioTrack(Self.french)

        try await world.streamIsReady(
            duration: Self.heatRuntime,
            tracks: TrackInventory(audio: Self.heatTracks, subtitles: [], selectedAudioID: Self.english.id))

        #expect(player.selectedAudioTrack == Self.french)
        #expect(world.engine.selectedAudioTrackID == Self.french.id)
    }

    @Test("picking a track the device can't decode, or the one already playing, sends nothing to the engine",
          arguments: [PlayerAudioScenarios.trueHD, PlayerAudioScenarios.english])
    func picksThatChangeNothing(_ pick: AudioTrack) async throws {
        let (_, world, player) = try await openHeat()
        try await engineFinds(Self.heatTracks, playing: Self.english, in: world)

        await player.selectAudioTrack(pick)

        #expect(world.engine.audioSwitches.isEmpty)
        #expect(player.selectedAudioTrack == Self.english)
    }

    @Test("a film played as the file opens on the audio language the server picks for the user, whichever track the engine picked",
          arguments: [
            (nil, PlayerAudioScenarios.french, PlayerAudioScenarios.english),
            ("fra", PlayerAudioScenarios.english, PlayerAudioScenarios.french),
          ] as [(String?, AudioTrack, AudioTrack)])
    func enginesPickFollowsTheUsersLanguage(remembered: String?, enginePick: AudioTrack, heard: AudioTrack) async throws {
        let (_, world, player) = try await openHeat(remembering: remembered)

        try await engineFinds(Self.heatTracks, playing: enginePick, in: world)

        #expect(world.engine.selectedAudioTrackID == heard.id)
        #expect(player.selectedAudioTrack == heard)
    }

    @Test("the user's audio language never moves the engine onto a track the device can't decode")
    func languageNeverPicksAnUndecodableTrack() async throws {
        let (_, world, player) = try await openHeat(
            serving: [Self.heatAudio[1], Self.heatAudio[2]], remembering: "eng")

        try await engineFinds([Self.french, Self.trueHD], playing: Self.french, in: world)

        #expect(world.engine.audioSwitches.isEmpty)
        #expect(player.selectedAudioTrack == Self.french)
    }

    @Test("a film from a file share lists the engine's audio tracks, and a pick switches it in the engine")
    func fileSharePickSwitchesInTheEngine() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        let player = try await world.openPlayer()
        try await engineFinds([Self.english, Self.french], playing: Self.english, in: world, of: .seconds(600))
        #expect(player.availableAudioTracks == [Self.english, Self.french])
        #expect(player.selectedAudioTrack == Self.english)

        await player.selectAudioTrack(Self.french)

        #expect(world.engine.selectedAudioTrackID == Self.french.id)
        #expect(player.selectedAudioTrack == Self.french)
    }

    @Test("an audio language picked on an episode played as the file is the one the next episode opens on")
    func nextEpisodeOpensOnThePickedLanguage() async throws {
        let served = [Served(language: "eng", title: "English"), Served(language: "fra", title: "French")]
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .streams("Severance S1E1", audio: served)
            .streams("Severance S1E2", audio: served)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        let found = [Self.english, Self.french]
        try await engineFinds(found, playing: Self.english, in: world, of: .seconds(50 * 60))
        try await world.until { player.nextEpisode?.name == "Severance S1E2" }
        await player.selectAudioTrack(Self.french)
        try await world.until { () async -> Bool in den.audioLanguage(of: "ana") == "fra" }

        await player.playNext()
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }
        try await engineFinds(found, playing: Self.english, in: world, of: .seconds(50 * 60))

        #expect(world.engine.selectedAudioTrackID == Self.french.id)
        #expect(player.selectedAudioTrack == Self.french)
    }

    // MARK: - On a transcode

    /// Ran by transcode, with Japanese and English audio, ten minutes in. With `watched`, the
    /// user stopped that many minutes in last time.
    private func openRan(watched minutes: Int? = nil) async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                Served(language: "jpn", title: "Japanese"),
                Served(language: "eng", title: "English"),
            ])
        if let minutes { den.watch("Ran", minutes: minutes) }
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: Self.ranRuntime)
        return (den, world, player)
    }

    /// Dune by transcode: English DTS 5.1, then English and French TrueHD 7.1, then French
    /// Dolby Digital+ 7.1, which the stream copies. The server converts the first three to AAC.
    private func openDune() async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Dune", in: "Films", minutes: 155)
            .streams("Dune", by: .transcode, audio: [
                Served(language: "eng", title: "English", codec: "dts", channels: 6),
                Served(language: "eng", title: "English", codec: "truehd", channels: 8),
                Served(language: "fra", title: "French", codec: "truehd", channels: 8),
                Served(language: "fra", title: "French", codec: "eac3", channels: 8),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Dune", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: Self.duneRuntime)
        return (den, world, player)
    }

    private func badges(_ player: PlayerViewModel) -> [[String]] { player.menu(.audio).rows.map(\.badges) }
    private func audioChip(_ player: PlayerViewModel) -> PlayerChip? { player.chips.first { $0.menu == .audio } }

    @Test("a track converted from 5.1 or less says the channels it is converted to on its badge and on the chip; a 7.1 track says none while the server has not shown what it makes of one")
    func convertedBadgeSaysTheChannels() async throws {
        let (_, world, player) = try await openDune()

        #expect(badges(player) == [["→ AAC 5.1"], ["→ AAC"], ["→ AAC"], []])
        #expect(audioChip(player)?.detail == "5.1")

        // The 5.1 track plays as 5.1, which says nothing of a 7.1 one.
        try await world.streamIsReady(
            duration: Self.duneRuntime, tracks: TrackInventory(audio: [], subtitles: [], playingAudioChannels: 6))

        #expect(badges(player) == [["→ AAC 5.1"], ["→ AAC"], ["→ AAC"], []])
    }

    @Test("a 7.1 track the server converts says no channels on the chip until the engine reports what plays, then says that count, and the film's other 7.1 track follows it")
    func sevenPointOneSaysWhatTheEngineHears() async throws {
        let (_, world, player) = try await openDune()
        let english71 = try #require(player.availableAudioTracks.dropFirst().first)

        await player.selectAudioTrack(english71)
        try await world.streamPlays(at: .seconds(600), of: Self.duneRuntime)
        #expect(player.selectedAudioTrack?.id == english71.id)
        #expect(audioChip(player)?.detail == nil)

        try await world.streamIsReady(
            duration: Self.duneRuntime, tracks: TrackInventory(audio: [], subtitles: [], playingAudioChannels: 6))

        #expect(audioChip(player)?.detail == "5.1")
        #expect(badges(player) == [["→ AAC 5.1"], ["→ AAC 5.1"], ["→ AAC 5.1"], []])
        #expect(player.selectedAudioTrack?.id == english71.id)
    }

    @Test("the channels heard of one episode's converted track say nothing of the next episode's")
    func nextEpisodeStartsUnheard() async throws {
        let audio = [Served(language: "eng", title: "English", codec: "truehd", channels: 8)]
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .streams("Severance S1E1", by: .transcode, audio: audio)
            .streams("Severance S1E2", by: .transcode, audio: audio)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        try await world.streamIsReady(
            duration: .seconds(3000), tracks: TrackInventory(audio: [], subtitles: [], playingAudioChannels: 6))
        #expect(badges(player) == [["→ AAC 5.1"]])
        try await world.until { player.nextEpisode != nil }

        await player.playNext()
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }

        #expect(badges(player) == [["→ AAC"]])
    }

    @Test("the channel count of a 7.1 track the stream copies says nothing of what the server converts a 7.1 track to")
    func copiedTrackTeachesNothing() async throws {
        let (_, world, player) = try await openDune()
        await player.selectAudioTrack(try #require(player.availableAudioTracks.last))
        try await world.streamPlays(at: .seconds(600), of: Self.duneRuntime)

        try await world.streamIsReady(
            duration: Self.duneRuntime, tracks: TrackInventory(audio: [], subtitles: [], playingAudioChannels: 8))

        #expect(badges(player) == [["→ AAC 5.1"], ["→ AAC"], ["→ AAC"], []])
        #expect(audioChip(player)?.detail == "7.1")
    }

    private func audio(_ name: String, of player: PlayerViewModel) throws -> AudioTrack {
        try #require(player.availableAudioTracks.first { $0.displayName == name })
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

    private func reportKinds(of den: FakeJellyfinServer) -> [FakeJellyfinServer.PlaybackReport.Kind] {
        den.playbackReports.map(\.kind).filter { $0 != .progress }
    }

    @Test("a transcode the user stopped partway through opens where they left off, and an audio switch reloads at the playing position")
    func switchReloadsAtThePlayingPosition() async throws {
        let (den, world, player) = try await openRan(watched: 10)
        #expect(den.playbackRequests.first?.startSeconds == 600)
        #expect(world.engine.loadedAssets.first?.startTime == .seconds(600))
        try await world.streamPlays(at: .seconds(900), of: Self.ranRuntime)

        await player.selectAudioTrack(try audio("English", of: player))

        #expect(den.playbackRequests.last?.startSeconds == 900)
        #expect(world.engine.loadedAssets.last?.startTime == .seconds(900))
    }

    @Test("an audio switch on a transcode holds the last frame, cuts the old audio before it loads the new stream into the same engine, and lets the frame go on the new stream's first frame")
    func switchHoldsTheFrameAcrossTheReload() async throws {
        let (_, world, player) = try await openRan()
        let surface = SurfaceLog(player)

        await player.selectAudioTrack(try audio("English", of: player))

        #expect(surface.calls == [.freeze])
        let calls = world.engine.calls
        let reload = try #require(calls.lastIndex(of: "load"))
        #expect(calls[..<reload].last == "pause")
        #expect(!calls.contains("teardown"))
        #expect(world.engines.count == 1)

        try await world.streamPlays(at: .seconds(600), of: Self.ranRuntime)
        try await world.streamPlays(at: .seconds(601), of: Self.ranRuntime)

        #expect(surface.calls == [.freeze, .unfreeze])
    }

    @Test("an audio switch made while paused comes back on a paused frame that lifts the cover, lets the held frame go, and opens a session the server hears start and stop")
    func pausedSwitchLiftsItsCoverOnThePausedFrame() async throws {
        let (den, world, player) = try await openRan()
        try await world.until { self.reportKinds(of: den) == [.started] }
        let surface = SurfaceLog(player)
        player.togglePlayPause()

        await player.selectAudioTrack(try audio("English", of: player))
        #expect(player.phase == .loading)
        try await world.streamPauses(at: .seconds(600), of: Self.ranRuntime)

        #expect(player.phase == .playing)
        #expect(surface.calls == [.freeze, .unfreeze])
        try await world.until { self.reportKinds(of: den) == [.started, .stopped, .started] }
        await world.closePlayer()
        #expect(reportKinds(of: den) == [.started, .stopped, .started, .stopped])
    }

    @Test("a paused frame before a film first plays keeps the cover up and tells the server nothing")
    func aPausedFrameBeforeTheFirstPlayOpensNothing() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()

        try await world.streamPauses(at: .seconds(30), of: Self.ranRuntime)
        #expect(player.phase == .loading)

        try await world.streamPlays(at: .seconds(600), of: Self.ranRuntime)
        try await world.until { self.reportKinds(of: den) == [.started] }
        #expect(den.playbackReports.first?.seconds == 600)
    }

    @Test("while an audio switch waits on the server, the stream it replaces can neither fail it nor pull the bar back")
    func theReplacedStreamIsIgnoredWhileTheSwitchResolves() async throws {
        let (den, world, player) = try await openRan()
        let english = try audio("English", of: player)
        let switching = try await reloading(den, world) { await player.selectAudioTrack(english) }
        await player.commitSeek(to: .seconds(3000))

        world.engine.push(.playing(600))
        world.engine.push(.failed(.assetNotPlayable))
        try await world.engine.settle()

        #expect(CMTimeGetSeconds(player.currentPosition) == 3000)
        #expect(player.phase == .loading)
        den.releaseResponses()
        await switching.value
        try await world.streamPlays(at: .seconds(3000), of: Self.ranRuntime)
        #expect(player.phase == .playing)
        #expect(CMTimeGetSeconds(player.currentPosition) == 3000)
    }

    @Test("an audio switch the server refuses plays on in the old audio, names what failed, and the bar keeps moving")
    func refusedSwitchPlaysOnInTheOldAudio() async throws {
        let (den, world, player) = try await openRan()
        let japanese = try audio("Japanese", of: player)
        let english = try audio("English", of: player)
        den.failNextPlaybackInfo()

        await player.selectAudioTrack(english)

        #expect(world.engine.isPlayingNow)
        #expect(player.phase == .playing)
        #expect(player.selectedAudioTrack == japanese)
        #expect(player.trackSwitchFailure?.requested == .audio(english))
        #expect(player.trackSwitchFailure?.fallback == .audio(japanese))
        #expect(world.engine.loadedAssets.count == 1)
        #expect(!world.engine.calls.contains("teardown"))
        try await world.streamPlays(at: .seconds(640), of: Self.ranRuntime)
        #expect(CMTimeGetSeconds(player.currentPosition) == 640)

        player.dismissTrackSwitchFailure()

        #expect(player.trackSwitchFailure == nil)
        #expect(player.phase == .playing)
    }

    @Test("an audio switch the server refuses, then a close, tells the server the film stopped once")
    func refusedSwitchThenCloseReportsOneStop() async throws {
        let (den, world, player) = try await openRan()
        try await world.until { self.reportKinds(of: den) == [.started] }
        den.failNextPlaybackInfo()
        await player.selectAudioTrack(try audio("English", of: player))

        await world.closePlayer()

        #expect(reportKinds(of: den) == [.started, .stopped])
    }

    @Test("an audio switch that fails while the player is leaving restarts no audio and shows no failure, and the old stream still drives the leaving bar")
    func switchFailingDuringTheExitStaysQuiet() async throws {
        let (den, world, player) = try await openRan()
        let japanese = try audio("Japanese", of: player)
        let english = try audio("English", of: player)
        let switching = try await reloading(den, world) { await player.selectAudioTrack(english) }

        player.beginExit()
        den.timeOutHeldResponses()
        await switching.value

        #expect(world.engine.calls.filter { $0 == "play" }.count == 1)
        #expect(player.trackSwitchFailure == nil)
        #expect(player.selectedAudioTrack == japanese)
        try await world.streamPauses(at: .seconds(640), of: Self.ranRuntime)
        #expect(CMTimeGetSeconds(player.currentPosition) == 640)
        await world.closePlayer()
    }

    @Test("an audio switch the server never answers gives up at its deadline and plays on in the old audio")
    func unansweredSwitchFallsBackAtItsDeadline() async throws {
        let (den, world, player) = try await openRan()
        let japanese = try audio("Japanese", of: player)
        let english = try audio("English", of: player)
        let switching = try await reloading(den, world) { await player.selectAudioTrack(english) }

        try await world.clock.waitForSleep(dueIn: .seconds(15))
        world.clock.advance(by: .seconds(15))
        await switching.value

        #expect(player.phase == .playing)
        #expect(player.selectedAudioTrack == japanese)
        #expect(player.trackSwitchFailure?.requested == .audio(english))
        #expect(world.engine.loadedAssets.count == 1)
    }

    @Test("retrying a refused audio switch asks the server for that track again, and it plays once the new stream is in")
    func retryAsksForTheRefusedTrackAgain() async throws {
        let (den, world, player) = try await openRan()
        let english = try audio("English", of: player)
        den.failNextPlaybackInfo()
        await player.selectAudioTrack(english)
        try #require(player.trackSwitchFailure != nil)

        await player.retryFailedTrackSwitch()

        #expect(player.trackSwitchFailure == nil)
        #expect(den.playbackRequests.map(\.audioStreamIndex) == [nil, 2, 2])
        #expect(player.selectedAudioTrack == english)
        #expect(player.phase == .loading)
        try await world.streamPlays(at: .seconds(600), of: Self.ranRuntime)
        #expect(player.phase == .playing)
    }

    @Test("a refused audio switch's failure goes away once the stream it fell back to fails and the film is retried")
    func retryingTheFilmDropsTheSwitchFailure() async throws {
        let (den, world, player) = try await openRan()
        den.failNextPlaybackInfo()
        await player.selectAudioTrack(try audio("English", of: player))
        try #require(player.trackSwitchFailure != nil)
        world.streamFailsToDecode()
        try await world.until {
            if case .failed = player.phase { true } else { false }
        }

        await player.retry()

        #expect(player.trackSwitchFailure == nil)
    }
}

/// The video host's freeze and unfreeze actions, as the player view installs them, recorded in
/// order.
@MainActor
private final class SurfaceLog {
    enum Call: Equatable { case freeze, unfreeze }

    private(set) var calls: [Call] = []

    init(_ player: PlayerViewModel) {
        player.freezeSurfaceAction = { [weak self] in self?.calls.append(.freeze) }
        player.unfreezeSurfaceAction = { [weak self] in self?.calls.append(.unfreeze) }
    }
}

extension FakePlaybackEngine {
    /// Every audio track the engine was told to switch to, in order.
    var audioSwitches: [String] { calls.filter { $0.hasPrefix("setAudioTrack(") } }
}
