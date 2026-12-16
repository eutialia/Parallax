import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// The audio menu of a bridged film played off a share. The film is a real Matroska file with
/// three audio tracks: English AC-3 5.1, which this device plays; French TTA mono, which the
/// bridge leaves out; and Japanese DTS 5.1, which the bridge converts to FLAC. AVPlayer lists the
/// two tracks it is handed, each under its language; the file titles the Japanese one "Commentary".
@MainActor
@Suite("Audio tracks of a bridged film on a share", .timeLimit(.minutes(1)))
struct FileAudioScenarios {
    private static let length = Duration.seconds(2)
    private static let english = AudioTrack(id: .avKitOption(0), displayName: "English", languageCode: "en")
    private static let japanese = AudioTrack(id: .avKitOption(1), displayName: "Japanese", languageCode: "ja")

    private func open(engineFinds found: [AudioTrack] = [english, japanese]) async throws -> (AppWorld, PlayerViewModel) {
        let film = try Data(contentsOf: try #require(
            Bundle.module.url(forResource: "Fixtures/three-audio-tracks", withExtension: "mkv")))
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(named: "Heat.mkv", contents: film)
        let player = try await world.openPlayer()
        try await world.streamIsReady(
            duration: Self.length, tracks: TrackInventory(audio: found, subtitles: [], selectedAudioID: found.first?.id))
        try await world.streamPlays(at: .zero, of: Self.length)
        return (world, player)
    }

    @Test("each audio row of a bridged film says what its track is made of, and the audio chip shows the playing track's channels")
    func rowsSayWhatTheTrackIsMadeOf() async throws {
        let (world, player) = try await open()

        let menu = player.menu(.audio)
        let delivered = menu.rows.filter(\.isEnabled)
        #expect(delivered.map(\.detail) == ["Dolby Digital · 5.1", "DTS · 5.1"])
        #expect(delivered.map(\.isSelected) == [true, false])
        let chip = try #require(player.chips.first { $0.menu == .audio })
        #expect(chip.label == "English")
        #expect(chip.detail == "5.1")
        await world.closePlayer()
    }

    @Test("each audio row of a bridged film is named by its language, and a track the file titles Commentary carries that after its language")
    func rowsAreNamedByLanguage() async throws {
        let (world, player) = try await open()

        #expect(player.menu(.audio).rows.filter(\.isEnabled).map(\.title) == ["English", "Japanese — Commentary"])

        world.touchControls(for: player).pick(try #require(player.menu(.audio).rows.last))
        try await world.engine.settle()
        try await world.until { player.chips.first { $0.menu == .audio }?.label == "Japanese — Commentary" }
    }

    @Test("a track the bridge converts carries → FLAC and its channels, the chip shows them while it plays, and the menu's footnote says some tracks are converted to FLAC on this device")
    func convertedTrackIsMarked() async throws {
        let (world, player) = try await open()

        let menu = player.menu(.audio)
        #expect(menu.rows.filter(\.isEnabled).map(\.badges) == [[], ["→ FLAC 5.1"]])
        world.touchControls(for: player).pick(try #require(menu.rows.last))
        try await world.engine.settle()
        try await world.until { player.chips.first { $0.menu == .audio }?.detail == "5.1" }
        #expect(menu.footnotes.contains("Some tracks are converted to FLAC on this device."))
        #expect(!menu.footnotes.contains("Lossless and surround tracks are transcoded to AAC on this device."))
    }

    @Test("a track the bridge leaves out is listed where the file has it, reads Not supported before what it is made of, and cannot be picked")
    func leftOutTrackIsListedAndCannotBePicked() async throws {
        let (world, player) = try await open()
        let french = try #require(TrackDisplay.languageName("fra"))

        let menu = player.menu(.audio)
        #expect(menu.rows.map(\.title) == ["English", french, "Japanese — Commentary"])
        #expect(menu.rows.map(\.detail) == ["Dolby Digital · 5.1", "Not supported · TTA · Mono", "DTS · 5.1"])
        #expect(menu.rows.map(\.isEnabled) == [true, false, true])
        #expect(menu.footnotes.contains("Some tracks use a format this device can't decode."))

        world.touchControls(for: player).pick(menu.rows[1])
        try await world.engine.settle()
        await player.selectAudioTrack(try #require(player.availableAudioTracks.first { $0.isUnsupported }))

        #expect(!world.engine.calls.contains { $0.hasPrefix("setAudioTrack(") })
        #expect(player.selectedAudioTrack?.id == Self.english.id)
    }

    @Test("when the engine lists another number of audio tracks than the bridge delivered, each row shows as the engine gave it, with no detail")
    func unpairedRowsShowNoDetail() async throws {
        let (world, player) = try await open(engineFinds: [Self.english])

        let menu = player.menu(.audio)
        #expect(menu.rows.filter(\.isEnabled).map(\.title) == ["English"])
        #expect(menu.rows.filter(\.isEnabled).map(\.detail) == [nil])
        #expect(menu.rows.filter(\.isEnabled).map(\.badges) == [[]])
        #expect(menu.rows.filter { !$0.isEnabled }.map(\.detail) == ["Not supported · TTA · Mono"])
        await world.closePlayer()
    }
}
