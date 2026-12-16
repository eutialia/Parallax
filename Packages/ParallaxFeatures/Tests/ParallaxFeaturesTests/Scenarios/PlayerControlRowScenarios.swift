import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// The player's control row and the menus its chips open: what each chip and row reads, and
/// what a pick does. The row comes up whole once the stream plays.
@MainActor
@Suite("Player chips and menus", .timeLimit(.minutes(1)))
struct PlayerControlRowScenarios {
    private typealias Served = FakeJellyfinServer.AudioTrack

    private static let runtime = Duration.seconds(170 * 60)
    private static let line = "1\n00:00:01,000 --> 00:00:04,000\nThe heat is on.\n"

    private static let english = AudioTrack(
        id: .avKitOption(0), displayName: "English", languageCode: "en", detailLabel: "AAC · Stereo")
    private static let french = AudioTrack(
        id: .avKitOption(1), displayName: "French", languageCode: "fr", detailLabel: "AC3 · 5.1")
    private static let trueHD = AudioTrack(
        id: .avKitOption(2), displayName: "English", languageCode: "en", detailLabel: "TrueHD · 7.1",
        isUnsupported: true)
    private static let fileAudio = [english, french, trueHD]
    private static let servedAudio = [
        Served(language: "eng", title: "English"),
        Served(language: "fra", title: "French", codec: "ac3", channels: 6),
        Served(language: "eng", title: "English", codec: "truehd", channels: 8),
    ]

    /// Heat, played as the file from Den: three audio tracks the engine finds, an English
    /// subtitle file the server lists, and `chapters`. Ana's account remembers `language` for
    /// audio, so the player plays that track.
    private func openHeat(
        chapters: [(String?, Int)] = [("Opening", 0), ("Heist", 3600)], remembering language: String = "fra"
    ) async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .streams("Heat", audio: Self.servedAudio, subtitles: [
                FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .srt(Self.line)),
            ])
            .chapters(of: "Heat", chapters)
        den.audioSettings(language: language, for: "ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        return (den, world, player)
    }

    private func enginePlays(_ found: [AudioTrack], picking picked: AudioTrack?, in world: AppWorld) async throws {
        try await world.streamIsReady(
            duration: Self.runtime, tracks: TrackInventory(audio: found, subtitles: [], selectedAudioID: picked?.id))
        try await world.streamPlays(at: .seconds(10), of: Self.runtime)
    }

    private func row(_ title: String, in menu: PlayerMenu) throws -> PlayerMenuRow {
        try #require(menu.rows.first { $0.title == title })
    }

    // MARK: - What the chips read

    @Test("a Jellyfin film played as the file shows no chips until it plays, then its audio track and channels, Off, 1× and Chapters")
    func directPlayChips() async throws {
        let (_, world, player) = try await openHeat()
        #expect(player.chips.isEmpty)

        try await enginePlays(Self.fileAudio, picking: Self.french, in: world)

        #expect(player.chips.map(\.menu) == [.audio, .subtitles, .speed, .chapters])
        #expect(player.chips.map(\.label) == ["French", nil, nil, "Chapters"])
        #expect(player.chips.map(\.detail) == ["5.1", nil, nil, nil])
        #expect(player.chips.map(\.accessibilityLabel) == [
            "Audio, French", "Subtitles, Off", "Playback speed, 1×", "Chapters",
        ])
        #expect(player.chips.allSatisfy { !$0.isLoading && $0.failureCount == 0 })
    }

    @Test("a film with no audio or subtitle tracks and no chapters shows the speed chip alone")
    func bareFilmShowsOnlySpeed() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()

        try await enginePlays([], picking: nil, in: world)

        #expect(player.chips.map(\.menu) == [.speed])
        #expect(player.chips.map(\.label) == [nil])
    }

    @Test("audio tracks with none playing yet read Audio on the chip and to VoiceOver alike")
    func audioWithNoneSelectedReadsAudio() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        let player = try await world.openPlayer()

        try await enginePlays(Self.fileAudio, picking: nil, in: world)

        let audio = try #require(player.chips.first)
        #expect(audio.menu == .audio)
        #expect(audio.label == "Audio")
        #expect(audio.detail == nil)
        #expect(audio.accessibilityLabel == "Audio")
    }

    @Test("a transcoded film's chips read the server's audio track and the channels it plays in; its menus mark the AAC re-encode and the burn-in, and say why")
    func transcodeChipsAndMenus() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                Served(language: "jpn", title: "Japanese", codec: "truehd", channels: 8),
                Served(language: "eng", title: "English"),
            ], subtitles: [
                FakeJellyfinServer.SubtitleTrack(language: "fra", title: "French", .srt(Self.line)),
                FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", .image, isEmbedded: true),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await world.streamIsReady(
            duration: .seconds(162 * 60), tracks: TrackInventory(audio: [], subtitles: [], playingAudioChannels: 6))
        try await world.streamPlays(at: .seconds(10), of: .seconds(162 * 60))
        let japanese = try #require(TrackDisplay.languageName("jpn"))
        let english = try #require(TrackDisplay.languageName("eng"))

        #expect(player.chips.map(\.label) == [japanese, nil, nil])
        #expect(player.chips.map(\.detail) == ["5.1", nil, nil])
        #expect(player.chips.map(\.accessibilityLabel) == ["Audio, \(japanese)", "Subtitles, Off", "Playback speed, 1×"])

        let audio = player.menu(.audio)
        #expect(audio.rows.map(\.title) == [japanese, english])
        #expect(audio.rows.map(\.badges) == [["→ AAC 5.1"], []])
        #expect(audio.rows.map(\.isSelected) == [true, false])
        #expect(audio.footnotes == ["Lossless and surround tracks are transcoded to AAC on this device."])

        let subtitles = player.menu(.subtitles)
        #expect(subtitles.rows.map(\.title) == ["Off", "French", "English"])
        #expect(subtitles.rows.map(\.badges) == [[], [], ["Burn-in"]])
        #expect(subtitles.rows.map(\.isSelected) == [true, false, false])
        #expect(subtitles.footnotes.contains("Image subtitles are burned into the video, which re-encodes the stream."))
    }

    @Test("an SMB film's chips read the engine's audio track, Off for its subtitle files and 1×, with no Chapters")
    func smbChipsAndMenus() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(beside: ["Heat.en.srt": Data(Self.line.utf8)])
        let player = try await world.openPlayer()
        try await enginePlays([Self.english], picking: Self.english, in: world)
        let english = try #require(TrackDisplay.languageName("en"))

        #expect(player.chips.map(\.menu) == [.audio, .subtitles, .speed])
        #expect(player.chips.map(\.label) == ["English", nil, nil])
        #expect(player.chips.map(\.detail) == ["Stereo", nil, nil])

        let subtitles = player.menu(.subtitles)
        #expect(subtitles.rows.map(\.id) == [.subtitlesOff] + player.availableSubtitleTracks.map { .track($0.id) })
        #expect(subtitles.rows.map(\.title) == ["Off", english])
        #expect(subtitles.footnotes == ["External subtitles are matched by filename or fetched automatically."])
        #expect(subtitles.leadingRowID == .subtitlesOff)
    }

    // MARK: - What the menus list

    @Test("the audio menu lists every track the file holds, dims the one this device can't decode and says why, and opens on the one playing")
    func audioMenuRows() async throws {
        let (_, world, player) = try await openHeat()
        try await enginePlays(Self.fileAudio, picking: Self.french, in: world)

        let menu = player.menu(.audio)

        #expect(menu.rows.map(\.title) == ["English", "French", "English"])
        #expect(menu.rows.map(\.detail) == ["AAC · Stereo", "AC3 · 5.1", "Not supported · TrueHD · 7.1"])
        #expect(menu.rows.map(\.isEnabled) == [true, true, false])
        #expect(menu.rows.map(\.isSelected) == [false, true, false])
        #expect(menu.rows.map(\.badges) == [[], [], []])
        #expect(menu.footnotes == ["Some tracks use a format this device can't decode."])
        #expect(menu.leadingRowID == .track(Self.french.id))
        #expect(menu.focusRowID == .track(Self.french.id))
    }

    @Test("with an undecodable track playing, the audio menu scrolls to it but focus lands on the first track that can be picked")
    func audioMenuFocusSkipsTheUndecodableTrack() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        let player = try await world.openPlayer()
        try await enginePlays([Self.trueHD, Self.french], picking: Self.trueHD, in: world)

        let menu = player.menu(.audio)

        #expect(menu.leadingRowID == .track(Self.trueHD.id))
        #expect(menu.focusRowID == .track(Self.french.id))
    }

    @Test("the speed menu lists half to double speed and ticks the one playing")
    func speedMenuRows() async throws {
        let (_, world, player) = try await openHeat()
        try await enginePlays(Self.fileAudio, picking: Self.french, in: world)

        let menu = player.menu(.speed)

        #expect(menu.rows.map(\.title) == ["0.5×", "0.75×", "1×", "1.25×", "1.5×", "2×"])
        #expect(menu.rows.map(\.isSelected) == [false, false, true, false, false, false])
        #expect(menu.leadingRowID == .rate(1))
    }

    @Test("the chapter menu numbers each chapter, names it, says where it starts, and marks the one the playhead is in")
    func chapterMenuRows() async throws {
        let (_, world, player) = try await openHeat(chapters: [("Opening", 0), (nil, 1800), ("Heist", 3600)])
        try await enginePlays(Self.fileAudio, picking: Self.french, in: world)

        let menu = player.menu(.chapters)

        #expect(menu.rows.map(\.number) == ["1", "2", "3"])
        #expect(menu.rows.map(\.title) == ["Opening", "Chapter 2", "Heist"])
        #expect(menu.rows.map(\.time) == ["0:00", "30:00", "1:00:00"])
        #expect(menu.rows.map(\.isSelected) == [true, false, false])
        #expect(menu.leadingRowID == menu.rows.first?.id)
    }

    @Test("a chapter the server names with nothing but spaces reads Chapter N in the menu, as on the scrub bar")
    func blankChapterNameReadsItsNumber() async throws {
        let (_, world, player) = try await openHeat(chapters: [(" ", 0), ("Heist", 3600)])
        try await enginePlays(Self.fileAudio, picking: Self.french, in: world)

        #expect(player.menu(.chapters).rows.map(\.title) == ["Chapter 1", "Heist"])
        #expect(player.timeReadout.bubbleChapter == "Chapter 1")
    }

    // MARK: - What a pick does

    @Test("picking an audio row switches the engine to it, closes the menu, renames the chip, and remembers the language on the server")
    func audioPick() async throws {
        let (den, world, player) = try await openHeat(remembering: "eng")
        try await enginePlays(Self.fileAudio, picking: Self.english, in: world)
        let controls = world.touchControls(for: player)
        controls.open(.audio)

        controls.pick(try row("French", in: player.menu(.audio)))

        #expect(controls.interaction.panel == nil)
        try await world.until { world.engine.selectedAudioTrackID == Self.french.id }
        #expect(player.chips.first?.label == "French")
        try await world.until { () async -> Bool in den.audioLanguage(of: "ana") == "fra" }
    }

    @Test("picking a subtitle row draws it, renames the chip, and remembers the language on the server; Off turns it off")
    func subtitlePick() async throws {
        let (den, world, player) = try await openHeat()
        try await enginePlays(Self.fileAudio, picking: Self.english, in: world)
        let controls = world.touchControls(for: player)

        controls.pick(try row("English", in: player.menu(.subtitles)))

        try await world.until { player.subtitleRenderer != nil }
        #expect(player.chips.map(\.label).dropFirst().first == "English")
        #expect(player.menu(.subtitles).rows.map(\.isSelected) == [false, true])
        try await world.until { () async -> Bool in den.subtitleLanguage(of: "ana") == "eng" }

        controls.pick(try row("Off", in: player.menu(.subtitles)))

        try await world.until { player.subtitleRenderer == nil }
        #expect(player.chips.map(\.label).dropFirst().first == .some(nil))
    }

    @Test("a subtitle still on its way spins its row and its chip, and VoiceOver hears it loading")
    func subtitleLoadingReads() async throws {
        let (den, world, player) = try await openHeat()
        try await enginePlays(Self.fileAudio, picking: Self.english, in: world)
        let controls = world.touchControls(for: player)
        den.holdResponses(to: .subtitles)

        controls.pick(try row("English", in: player.menu(.subtitles)))

        try await world.until { player.selectedSubtitleTrack != nil }
        let chip = try #require(player.chips.first { $0.menu == .subtitles })
        #expect(chip.isLoading)
        #expect(chip.accessibilityLabel == "Subtitles, English, loading")
        #expect(player.menu(.subtitles).rows.map(\.loadingLabel) == [nil, "Loading"])

        den.releaseResponses()
        try await world.until { player.subtitleRenderer != nil }
        #expect(player.chips.first { $0.menu == .subtitles }?.accessibilityLabel == "Subtitles, English")
        #expect(player.menu(.subtitles).rows.allSatisfy { $0.loadingLabel == nil })
    }

    @Test("a subtitle the server never sends puts the chip back on Off, stops its spinner, and counts one failure for the chip to shake on")
    func failedSubtitleFetchCountsOnTheChip() async throws {
        let (den, world, player) = try await openHeat()
        try await enginePlays(Self.fileAudio, picking: Self.english, in: world)
        let controls = world.touchControls(for: player)
        den.holdResponses(to: .subtitles)

        controls.pick(try row("English", in: player.menu(.subtitles)))
        try await world.until { den.heldResponseCount == 1 }
        den.timeOutHeldResponses()

        try await world.until { player.chips.first { $0.menu == .subtitles }?.failureCount == 1 }
        let chip = try #require(player.chips.first { $0.menu == .subtitles })
        #expect(chip.label == nil)
        #expect(!chip.isLoading)
        #expect(chip.accessibilityLabel == "Subtitles, Off")
    }

    @Test("picking a speed row plays at that speed and the chip reads it")
    func speedPick() async throws {
        let (_, world, player) = try await openHeat()
        try await enginePlays(Self.fileAudio, picking: Self.english, in: world)
        let controls = world.touchControls(for: player)

        controls.pick(try row("1.5×", in: player.menu(.speed)))

        try await world.until { world.engine.rate == 1.5 }
        let speed = try #require(player.chips.first { $0.menu == .speed })
        #expect(speed.label == "1.5×")
        #expect(speed.accessibilityLabel == "Playback speed, 1.5×")
    }

    @Test("picking a chapter row seeks to where it starts")
    func chapterPick() async throws {
        let (_, world, player) = try await openHeat()
        try await enginePlays(Self.fileAudio, picking: Self.english, in: world)
        let controls = world.touchControls(for: player)

        controls.pick(try row("Heist", in: player.menu(.chapters)))

        try await world.until { world.engine.calls.contains("seek(3600.0)") }
    }

    // MARK: - What the chips read, as the shelf leaves them

    @Test("the Subtitles chip shows only its symbol while off, and with a track on reads its name with SDH, Forced, or Forced · SDH beside it")
    func subtitlesChipReadsItsTrack() async throws {
        let (world, player) = try await Self.openShareFilmWithTaggedSubtitles()
        #expect(Self.chip(.subtitles, of: player)?.label == nil)
        #expect(Self.chip(.subtitles, of: player)?.detail == nil)

        for (track, tags) in zip(Self.taggedSubtitles, [nil, "SDH", "Forced", "Forced · SDH"]) {
            await player.selectSubtitleTrack(track)
            #expect(Self.chip(.subtitles, of: player)?.label == "English")
            #expect(Self.chip(.subtitles, of: player)?.detail == tags)
        }
        await world.closePlayer()
    }

    @Test("the Speed chip shows only its symbol at 1x and reads the rate at any other speed")
    func speedChipReadsOffDefault() async throws {
        let (world, player) = try await Self.openShareFilmWithTaggedSubtitles()
        #expect(Self.chip(.speed, of: player)?.label == nil)

        await player.setPlaybackRate(1.5)
        #expect(Self.chip(.speed, of: player)?.label == "1.5×")

        await player.setPlaybackRate(1)
        #expect(Self.chip(.speed, of: player)?.label == nil)
        await world.closePlayer()
    }

    @Test("VoiceOver reads every chip in full, Off and 1x included")
    func chipsReadInFull() async throws {
        let (world, player) = try await Self.openShareFilmWithTaggedSubtitles()
        #expect(Self.chip(.subtitles, of: player)?.accessibilityLabel == "Subtitles, Off")
        #expect(Self.chip(.speed, of: player)?.accessibilityLabel == "Playback speed, 1×")

        await player.selectSubtitleTrack(Self.taggedSubtitles[3])
        #expect(Self.chip(.subtitles, of: player)?.accessibilityLabel == "Subtitles, English, Forced · SDH")
        await world.closePlayer()
    }

    /// Four English subtitle tracks AVPlayer finds in a share film: plain, SDH, forced, and both.
    private static let taggedSubtitles = [(false, false), (false, true), (true, false), (true, true)].enumerated().map {
        SubtitleTrack(id: .avKitOption($0.offset), displayName: "English", languageCode: "en",
                      isForced: $0.element.0, isSDH: $0.element.1)
    }

    private static func openShareFilmWithTaggedSubtitles() async throws -> (AppWorld, PlayerViewModel) {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        let player = try await world.openPlayer()
        try await world.streamIsReady(duration: runtime, tracks: TrackInventory(audio: [], subtitles: taggedSubtitles))
        try await world.streamPlays(at: .seconds(10), of: runtime)
        return (world, player)
    }

    private static func chip(_ menu: PlayerTrackMenuKind, of player: PlayerViewModel) -> PlayerChip? {
        player.chips.first { $0.menu == menu }
    }
}
