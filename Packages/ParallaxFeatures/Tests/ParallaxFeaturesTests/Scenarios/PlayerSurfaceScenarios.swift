import Foundation
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfinTestSupport
import Testing

/// What the player puts over its video in each phase, what its loading scrim says, and what the
/// scrub bar reads.
@MainActor
@Suite("The player's surface", .timeLimit(.minutes(1)))
struct PlayerSurfaceScenarios {
    @Test("an opening film mounts its video with the picture hidden under the loading scrim, captioned and read as Loading video as before the player exists, with nothing over it; once it plays the picture shows, the scrim goes and the overlays may show")
    func anOpeningFilm() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()

        #expect(player.showsVideo)
        #expect(!player.showsPicture)
        #expect(player.showsLoadingScrim)
        #expect(player.loaderTitle == PlayerViewModel.LoaderCaption.loadingVideo)
        #expect(player.loaderAccessibilityLabel == "Loading video")
        #expect(!player.showsPlaybackOverlays)

        try await world.streamPlays(at: .seconds(600), of: .seconds(10200))

        #expect(player.showsVideo)
        #expect(player.showsPicture)
        #expect(!player.showsLoadingScrim)
        #expect(player.showsPlaybackOverlays)
    }

    @Test("a stall over a playing film brings the scrim back, read as Buffering, and leaves the overlays up")
    func aStallBringsTheScrimBack() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))

        try await heat.buffers(3000, .projected)

        #expect(heat.player.showsLoadingScrim)
        #expect(heat.player.loaderAccessibilityLabel == "Buffering")
        #expect(heat.player.showsPlaybackOverlays)
    }

    @Test("an audio switch's scrim is read as Switching audio and the track it switches to, keeps the picture under it, and hides the overlays until the new stream plays")
    func anAudioSwitchsScrim() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English"),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        let english = try #require(player.availableAudioTracks.first { $0.displayName == "English" })

        await player.selectAudioTrack(english)

        #expect(player.showsLoadingScrim)
        #expect(player.loaderAccessibilityLabel == "Switching audio, English")
        #expect(player.showsPicture)
        #expect(!player.showsPlaybackOverlays)
    }

    @Test("an audio switch picked before the film first plays keeps the picture hidden under its scrim, past a paused frame, until the new stream plays")
    func anAudioSwitchBeforeTheFirstPlay() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
                FakeJellyfinServer.AudioTrack(language: "eng", title: "English"),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        let english = try #require(player.availableAudioTracks.first { $0.displayName == "English" })

        await player.selectAudioTrack(english)

        #expect(player.loaderAccessibilityLabel == "Switching audio, English")
        #expect(!player.showsPicture)

        try await world.streamPauses(at: .zero, of: .seconds(162 * 60))

        #expect(player.showsLoadingScrim)
        #expect(!player.showsPicture)

        try await world.streamPlays(at: .zero, of: .seconds(162 * 60))

        #expect(!player.showsLoadingScrim)
        #expect(player.showsPicture)
    }

    @Test("a burn-in the server declined offers its retry only once the stream it went back to shows a frame, not over the loading scrim")
    func aDeclinedBurnInsScrimWaitsForTheFrame() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                FakeJellyfinServer.AudioTrack(language: "jpn", title: "Japanese"),
            ], subtitles: [
                FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .image, isEmbedded: true),
            ])
            .declineBurnIn(of: "Ran")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))
        let picture = try #require(player.availableSubtitleTracks.first { $0.displayName == "English" })

        await player.selectSubtitleTrack(picture)
        try await world.until { player.trackSwitchFailure != nil }

        #expect(player.showsLoadingScrim)
        #expect(player.trackSwitchScrim == nil)

        try await world.streamPlays(at: .seconds(600), of: .seconds(162 * 60))

        #expect(player.trackSwitchScrim?.retry == "Try again")
    }

    @Test("a stopped film takes down its video and the loading scrim, and its scrim is announced with why")
    func aStoppedFilm() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        world.nas.setFileSizeOutcome(.fails(FileShareError.notFound))

        let player = try await world.openPlayerToItsError()

        #expect(!player.showsVideo)
        #expect(!player.showsLoadingScrim)
        #expect(!player.showsPlaybackOverlays)
        #expect(player.stoppedScrim?.announcement == "Playback stopped. Couldn't find that item.")
    }

    @Test("the scrub bar reads the time at its head, the time left, and the chapter the head is in, and rolls its digits by those seconds; at the end the time left reads the whole length")
    func theScrubBarsReadout() async throws {
        let heat = try await HeatAtTenMinutes.open(chapters: [("Opening", 0), ("Heist", 3600)])

        let atTen = heat.player.timeReadout
        #expect(atTen.elapsed == "10:00")
        #expect(atTen.remaining == "-2:40:00")
        #expect(atTen.bubbleTime == "10:00")
        #expect(atTen.bubbleChapter == "Chapter 1 · Opening")
        #expect(atTen.elapsedSeconds == 600)
        #expect(atTen.remainingSeconds == 9600)

        try await heat.plays(10200)

        let atTheEnd = heat.player.timeReadout
        #expect(atTheEnd.elapsed == "2:50:00")
        #expect(atTheEnd.remaining == "2:50:00")
        #expect(atTheEnd.remainingSeconds == 10200)
        #expect(atTheEnd.bubbleChapter == "Chapter 2 · Heist")
    }

    @Test("before the film's length is known the scrub bar reads where it is, and no time left or bubble")
    func theReadoutBeforeTheLength() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Ran", in: "Films", minutes: 162)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)

        let readout = try await world.openPlayer().timeReadout

        #expect(readout.elapsed == "0:00")
        #expect(readout.remaining == "")
        #expect(readout.bubbleTime == nil)
        #expect(readout.bubbleChapter == nil)
        #expect(readout.elapsedSeconds == 0)
        #expect(readout.remainingSeconds == 0)
    }
}
