import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// The tracks a video opens on, by the Playback settings, and what a switch in the player does to
/// them.
@MainActor
@Suite("The languages a video opens on", .timeLimit(.minutes(1)))
struct TrackPreferenceScenarios {
    private typealias Served = FakeJellyfinServer.AudioTrack
    private typealias ServedSubtitle = FakeJellyfinServer.SubtitleTrack

    private nonisolated static let english = AudioTrack(id: .avKitOption(0), displayName: "English", languageCode: "en")
    private nonisolated static let french = AudioTrack(id: .avKitOption(1), displayName: "French", languageCode: "fr")
    private nonisolated static let englishSubtitle = SubtitleTrack(
        id: .avKitOption(0), displayName: "English", languageCode: "en", isForced: false)
    private nonisolated static let sdhEnglish = SubtitleTrack(
        id: .avKitOption(1), displayName: "English SDH", languageCode: "en", isForced: false, isSDH: true)
    private static let line = "1\n00:00:01,000 --> 00:00:04,000\nThe heat is on.\n"
    private static let runtime = Duration.seconds(600)

    private static func settings(
        audio: String? = nil, subtitles: TrackSettings.Subtitles = .automatic, rule: TrackSettings.Rule = .lastUsed,
        savesToJellyfin: Bool = true
    ) -> TrackSettings {
        var settings = TrackSettings()
        settings.audio = audio
        settings.subtitles = subtitles
        settings.rule = rule
        settings.savesToJellyfin = savesToJellyfin
        return settings
    }

    /// The app with `settings` saved by an earlier launch, one SMB share, and `accounts` signed in.
    private func launch(
        _ settings: TrackSettings = TrackSettings(), signedIn accounts: [(server: FakeJellyfinServer, user: String)] = []
    ) async throws -> AppWorld {
        let world = try await AppWorld.launch(
            signedIn: accounts, savedSMB: [(AppWorld.smbServer, "hunter2")],
            savedSettings: [TrackPreferences.key.name: try JSONEncoder().encode(settings)])
        try await world.until { world.app.trackPreferences.settings == settings }
        return world
    }

    /// Opens a film off the share, in which the engine finds `audio` and `subtitles`, playing the
    /// first audio track and showing `shown`.
    private func openShareFilm(
        in world: AppWorld, named name: String = "Heat.mp4", beside siblings: [String: Data] = [:],
        audio: [AudioTrack] = [english, french], subtitles: [SubtitleTrack] = [], showing shown: SubtitleTrack? = nil
    ) async throws -> PlayerViewModel {
        try await world.playSMBFilm(named: name, beside: siblings)
        let player = try await world.openPlayer()
        try await engineFinds(audio, subtitles, showing: shown, in: world)
        return player
    }

    private func engineFinds(
        _ audio: [AudioTrack], _ subtitles: [SubtitleTrack] = [], showing shown: SubtitleTrack? = nil, in world: AppWorld
    ) async throws {
        try await world.streamIsReady(duration: Self.runtime, tracks: TrackInventory(
            audio: audio, subtitles: subtitles, selectedAudioID: audio.first?.id, selectedSubtitleID: shown?.id))
        try await world.streamPlays(at: .seconds(1), of: Self.runtime)
    }

    private static func den(
        by delivery: PlaybackMethod = .directPlay, audio: [FakeJellyfinServer.AudioTrack] = [
            .init(language: "eng", title: "English"), .init(language: "fra", title: "French"),
        ], subtitles: [FakeJellyfinServer.SubtitleTrack] = []
    ) -> FakeJellyfinServer {
        FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 10)
            .streams("Ran", by: delivery == .transcode ? .transcode : .directPlay, audio: audio, subtitles: subtitles)
    }

    // MARK: - The last used languages

    @Test("An audio language switched to on one share film is the one the next opens on, after a relaunch too")
    func shareAudioIsRemembered() async throws {
        let world = try await launch()
        let player = try await openShareFilm(in: world)
        #expect(player.selectedAudioTrack == Self.english)
        await player.selectAudioTrack(Self.french)
        #expect(world.app.trackPreferences.settings.audio == "fr")
        try await world.until { () async in world.persistedTrackSettings?.audio == "fr" }
        await world.closePlayer()
        await world.relaunch()
        try await world.until { world.app.trackPreferences.settings.audio == "fr" }

        let next = try await openShareFilm(in: world, named: "Ran.mp4")

        #expect(next.selectedAudioTrack == Self.french)
        #expect(world.engine.selectedAudioTrackID == Self.french.id)
    }

    @Test("A subtitle switched on in one share film is on in the next, and Off is remembered the same way, over one the engine turns on")
    func shareSubtitleIsRemembered() async throws {
        let world = try await launch()
        let player = try await openShareFilm(in: world, beside: ["Heat.fr.srt": Data(Self.line.utf8)])
        #expect(player.selectedSubtitleTrack == nil)
        await player.selectSubtitleTrack(try #require(player.availableSubtitleTracks.first))
        try await world.until { player.subtitleRenderer != nil }
        try await world.closePlayerAndSlideOut()

        let next = try await openShareFilm(in: world, named: "Ran.mp4", beside: [
            "Ran.en.srt": Data(Self.line.utf8), "Ran.fr.srt": Data(Self.line.utf8),
        ])
        try await world.until { next.subtitleRenderer != nil }
        #expect(next.selectedSubtitleTrack?.languageCode == "fr")
        await next.selectSubtitleTrack(nil)
        #expect(world.app.trackPreferences.settings.subtitles == .off)
        try await world.closePlayerAndSlideOut()

        let last = try await openShareFilm(
            in: world, named: "Alien.mp4", subtitles: [Self.englishSubtitle], showing: Self.englishSubtitle)
        #expect(last.selectedSubtitleTrack == nil)
        #expect(world.engine.calls.contains { $0.hasPrefix("setSubtitleTrack(") })
        #expect(world.engine.selectedSubtitleTrackID == nil)
    }

    @Test("A language switched to on a share film is the one a Jellyfin film opens on, and is saved to the account")
    func shareSwitchReachesJellyfin() async throws {
        let den = Self.den()
        let world = try await launch(signedIn: [(den, "ana")])
        await (try await openShareFilm(in: world)).selectAudioTrack(Self.french)
        try await world.until { () async in den.audioLanguage(of: "ana") == "fra" }
        try await world.closePlayerAndSlideOut()

        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await engineFinds([Self.english, Self.french], in: world)

        #expect(player.selectedAudioTrack == Self.french)
    }

    @Test("The next film of a share folder, opened in the same player, opens on the languages switched to")
    func nextInTheSamePlayer() async throws {
        let world = try await launch()
        let player = try await openShareFilm(in: world, beside: [
            "Ran.mp4": AppWorld.mp4Bytes, "Heat.fr.srt": Data(Self.line.utf8), "Ran.fr.srt": Data(Self.line.utf8),
        ])
        await player.selectAudioTrack(Self.french)
        await player.selectSubtitleTrack(try #require(player.availableSubtitleTracks.first))
        try await world.until { world.app.trackPreferences.settings.subtitles == .language("fr") }

        await player.playNext()
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }
        try await engineFinds([Self.english, Self.french], in: world)

        #expect(player.title == "Ran")
        try await world.until { player.subtitleRenderer != nil }
        #expect(world.engine.selectedAudioTrackID == Self.french.id)
    }

    @Test("A Jellyfin film opens on the languages set over those its account asks for, and one played as the file is asked for once")
    func settingWinsOverTheAccount() async throws {
        let den = Self.den(subtitles: [
            ServedSubtitle(language: "eng", title: "English", .srt(Self.line), isServerDefault: true),
            ServedSubtitle(language: "fra", title: "French", .srt(Self.line)),
        ]).audioSettings(language: "eng", for: "ana")
        let world = try await launch(
            Self.settings(audio: "fr", subtitles: .language("fr"), savesToJellyfin: false), signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await engineFinds([Self.english, Self.french], in: world)

        #expect(player.selectedAudioTrack == Self.french)
        try await world.until { player.subtitleRenderer != nil }
        #expect(player.selectedSubtitleTrack?.languageCode == "fra")
        #expect(den.playbackRequests.count == 1)
    }

    @Test("With saving to Jellyfin off, a switch on a Jellyfin film is the next film's language and never reaches the account")
    func switchStaysOnTheDevice() async throws {
        let den = Self.den()
        let world = try await launch(Self.settings(savesToJellyfin: false), signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await engineFinds([Self.english, Self.french], in: world)
        await player.selectAudioTrack(Self.french)
        try await world.closePlayerAndSlideOut()

        #expect(try await openShareFilm(in: world).selectedAudioTrack == Self.french)
        #expect(den.configurationReads == 0)
    }

    // Changed: a subtitle with no language used to be remembered as subtitles off.
    @Test("Switching to a track that names no language changes nothing for the next video", arguments: [nil, "und"] as [String?])
    func unnamedLanguageIsNotRemembered(tag: String?) async throws {
        let settings = Self.settings(audio: "en", subtitles: .language("ja"))
        let world = try await launch(settings)
        let audio = AudioTrack(id: .avKitOption(1), displayName: "Track 2", languageCode: tag)
        let subtitle = SubtitleTrack(id: .avKitOption(0), displayName: "Track 1", languageCode: tag, isForced: false)
        let player = try await openShareFilm(in: world, audio: [Self.english, audio], subtitles: [subtitle])

        await player.selectAudioTrack(audio)
        await player.selectSubtitleTrack(subtitle)

        #expect(player.selectedAudioTrack == audio)
        #expect(player.selectedSubtitleTrack == subtitle)
        #expect(world.app.trackPreferences.settings == settings)
    }

    // MARK: - Always these languages

    @Test("With the languages fixed, a switch lasts for that video only: the setting and the account keep theirs, and the next video opens on the setting")
    func fixedLanguagesOutlastASwitch() async throws {
        let den = Self.den()
        let settings = Self.settings(audio: "fr", subtitles: .off, rule: .fixed)
        let world = try await launch(settings, signedIn: [(den, "ana")])
        let player = try await openShareFilm(in: world, subtitles: [Self.englishSubtitle])
        #expect(player.selectedAudioTrack == Self.french)

        await player.selectAudioTrack(Self.english)
        await player.selectSubtitleTrack(Self.englishSubtitle)

        #expect(player.selectedAudioTrack == Self.english)
        #expect(world.app.trackPreferences.settings == settings)
        try await world.closePlayerAndSlideOut()
        let next = try await openShareFilm(
            in: world, named: "Ran.mp4", subtitles: [Self.englishSubtitle], showing: Self.englishSubtitle)
        #expect(next.selectedAudioTrack == Self.french)
        #expect(next.selectedSubtitleTrack == nil)
        #expect(den.configurationReads == 0)
    }

    // MARK: - What a video has

    @Test("A video without the languages set opens on the engine's own tracks, and the setting stays")
    func missingLanguageFallsBack() async throws {
        let settings = Self.settings(audio: "ja", subtitles: .language("ja"))
        let world = try await launch(settings)

        let player = try await openShareFilm(in: world, subtitles: [Self.englishSubtitle], showing: Self.englishSubtitle)

        #expect(player.selectedAudioTrack == Self.english)
        #expect(player.selectedSubtitleTrack == Self.englishSubtitle)
        #expect(world.engine.audioSwitches.isEmpty)
        #expect(world.app.trackPreferences.settings == settings)
    }

    @Test("A Jellyfin video without the language set opens on the one the account asks for")
    func missingLanguageFallsBackToTheAccount() async throws {
        let den = Self.den(subtitles: [
            ServedSubtitle(language: "eng", title: "English", .srt(Self.line), isServerDefault: true),
        ]).audioSettings(language: "fra", for: "ana")
        let settings = Self.settings(audio: "ja", subtitles: .language("ja"))
        let world = try await launch(settings, signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await engineFinds([Self.english, Self.french], in: world)

        #expect(player.selectedAudioTrack == Self.french)
        try await world.until { player.subtitleRenderer != nil }
        #expect(player.selectedSubtitleTrack?.languageCode == "eng")
        #expect(world.app.trackPreferences.settings == settings)
    }

    @Test("A track in the language set that the device can't decode is passed over for one it can, or for the engine's own")
    func undecodableTrackIsPassedOver() async throws {
        let undecodable = AudioTrack(id: .avKitOption(1), displayName: "French", languageCode: "fr", isUnsupported: true)
        let playable = AudioTrack(id: .avKitOption(2), displayName: "French", languageCode: "fr")
        let world = try await launch(Self.settings(audio: "fr"))

        let both = try await openShareFilm(in: world, audio: [Self.english, undecodable, playable])
        #expect(both.selectedAudioTrack == playable)
        try await world.closePlayerAndSlideOut()

        let alone = try await openShareFilm(in: world, named: "Ran.mp4", audio: [Self.english, undecodable])
        #expect(alone.selectedAudioTrack == Self.english)
        #expect(world.engine.audioSwitches.isEmpty)
    }

    @Test("A subtitle stored in a share film, in the language set, is on when the film opens")
    func storedSubtitleOpens() async throws {
        let film = try Data(contentsOf: try #require(
            Bundle.module.url(forResource: "Fixtures/text-subtitles-two-languages", withExtension: "mkv")))
        let world = try await launch(Self.settings(subtitles: .language("fr")))
        try await world.playSMBFilm(named: "Heat.mkv", contents: film)
        let player = try await world.openPlayer()
        try await world.engineFetchesTheWholeFilm()

        try await engineFinds([Self.english], in: world)

        try await world.until { player.subtitleRenderer != nil }
        #expect(TrackLanguage.matches(player.selectedSubtitleTrack?.languageCode, "fr"))
    }

    @Test("When the engine already shows a subtitle in the language set, as it does for a viewer who asks for SDH, it stays")
    func enginesOwnSubtitleInTheLanguageStays() async throws {
        let world = try await launch(Self.settings(subtitles: .language("eng")))

        let player = try await openShareFilm(
            in: world, subtitles: [Self.englishSubtitle, Self.sdhEnglish], showing: Self.sdhEnglish)

        #expect(player.selectedSubtitleTrack == Self.sdhEnglish)
    }

    @Test("A subtitle the engine draws, in the language set, replaces the one it opened with: another language, a forced one, or the other Chinese script",
          arguments: [("en", false, "fr"), ("fr", true, "fr"), ("zh-Hant", false, "zh-Hans")])
    func enginesSubtitleIsReplaced(shown: String, forced: Bool, wanted: String) async throws {
        let opened = SubtitleTrack(id: .avKitOption(0), displayName: "Opened", languageCode: shown, isForced: forced)
        let full = SubtitleTrack(id: .avKitOption(1), displayName: "Wanted", languageCode: wanted, isForced: false)
        let world = try await launch(Self.settings(subtitles: .language(wanted)))

        let player = try await openShareFilm(in: world, subtitles: [opened, full], showing: opened)

        #expect(player.selectedSubtitleTrack == full)
        #expect(world.engine.selectedSubtitleTrackID == full.id)
    }

    @Test("With subtitles Off, a picked one that can't be read is not remembered, and goes back to none, not to the one the engine opened with")
    func offIsWhatAFailedPickGoesBackTo() async throws {
        let world = try await launch(Self.settings(subtitles: .off))
        let player = try await openShareFilm(
            in: world, beside: ["Heat.fr.srt": Data()], subtitles: [Self.englishSubtitle], showing: Self.englishSubtitle)

        await player.selectSubtitleTrack(try #require(player.availableSubtitleTracks.first(where: \.isExternal)))

        try await world.until { player.subtitleFetchFailureTick == 1 }
        #expect(player.selectedSubtitleTrack == nil)
        #expect(world.engine.selectedSubtitleTrackID == nil)
        #expect(world.app.trackPreferences.settings.subtitles == .off)
    }

    @Test("A subtitle picked while the film is still opening is not replaced by the language set, nor is one picked and turned off again",
          arguments: [false, true])
    func pickWhileOpeningStands(turnedOff: Bool) async throws {
        let world = try await launch(Self.settings(subtitles: .language("en"), rule: .fixed))
        try await world.playSMBFilm(beside: ["Heat.en.srt": Data(Self.line.utf8), "Heat.fr.srt": Data(Self.line.utf8)])
        let player = try await world.openPlayer()
        try await world.until { !player.availableSubtitleTracks.isEmpty }
        let french = try #require(player.availableSubtitleTracks.first { $0.languageCode == "fr" })
        await player.selectSubtitleTrack(french)
        if turnedOff { await player.selectSubtitleTrack(nil) }

        try await engineFinds([Self.english], in: world)

        #expect(player.selectedSubtitleTrack == (turnedOff ? nil : french))
    }

    @Test("Subtitles turned Off while the film is still opening stay off, over the language set and over one the engine turns on, and Off is remembered")
    func offWhileOpeningStands() async throws {
        let world = try await launch(Self.settings(subtitles: .language("en")))
        try await world.playSMBFilm(beside: ["Heat.en.srt": Data(Self.line.utf8)])
        let player = try await world.openPlayer()
        try await world.until { !player.availableSubtitleTracks.isEmpty }

        await player.selectSubtitleTrack(nil)
        let calls = world.engine.calls.count
        try await engineFinds([Self.english], [Self.sdhEnglish], showing: Self.sdhEnglish, in: world)

        #expect(player.selectedSubtitleTrack == nil)
        #expect(world.engine.calls.dropFirst(calls).last { $0.hasPrefix("setSubtitleTrack(") } == "setSubtitleTrack(nil)")
        #expect(world.app.trackPreferences.settings.subtitles == .off)
    }

    // MARK: - On a transcode

    @Test("Subtitles turned Off while the server prepares a resumed film's stream stay off")
    func offWhileTheServerPreparesStands() async throws {
        let den = Self.den(by: .transcode, subtitles: [ServedSubtitle(language: "eng", title: "English", .srt(Self.line))])
            .watch("Ran", minutes: 5)
        let world = try await launch(Self.settings(subtitles: .language("en")), signedIn: [(den, "ana")])
        den.holdResponses(to: .hlsPlaylists)
        try await world.play("Ran", on: den)
        let opening = Task { try await world.openPlayer() }
        try await world.until { world.player?.selectedSubtitleTrack != nil }

        await world.player?.selectSubtitleTrack(nil)
        den.releaseResponses()
        let player = try await opening.value
        try await world.streamPlays(at: .seconds(300), of: Self.runtime)

        #expect(player.selectedSubtitleTrack == nil)
        #expect(player.subtitleRenderer == nil)
    }

    private func openRanByTranscode(
        _ settings: TrackSettings, subtitles: [FakeJellyfinServer.SubtitleTrack] = []
    ) async throws -> (FakeJellyfinServer, AppWorld, PlayerViewModel) {
        let den = Self.den(by: .transcode, subtitles: subtitles)
        let world = try await launch(settings, signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: Self.runtime)
        return (den, world, player)
    }

    @Test("A film the server transcodes opens on the audio language set: the server is asked again for that track before the stream is opened, and once when it already offered it",
          arguments: [("fr", [nil, 2], "fra"), ("en", [nil], "eng"), ("ja", [nil], "eng")] as [(String, [Int?], String)])
    func transcodeOpensOnTheLanguage(language: String, asked: [Int?], heard: String) async throws {
        let (den, world, player) = try await openRanByTranscode(Self.settings(audio: language))

        #expect(den.playbackRequests.map(\.audioStreamIndex) == asked)
        #expect(world.engine.loadedAssets.count == 1)
        #expect(player.selectedAudioTrack?.languageCode == heard)
    }

    @Test("A transcoded film played from the beginning opens on the audio language set too")
    func transcodeFromTheBeginning() async throws {
        let den = Self.den(by: .transcode)
        let world = try await launch(Self.settings(audio: "fr"), signedIn: [(den, "ana")])
        world.app.playback.play(
            ItemID(rawValue: den.itemID(of: "Ran")), in: try await world.session(on: den), fromBeginning: true)
        let player = try await world.openPlayer()

        #expect(den.playbackRequests.map(\.audioStreamIndex) == [nil, 2])
        #expect(player.selectedAudioTrack?.languageCode == "fra")
    }

    @Test("An audio language switched to on a transcoded film is the next video's, and is saved to the account")
    func transcodeSwitchIsRemembered() async throws {
        let (den, world, player) = try await openRanByTranscode(Self.settings())
        await player.selectAudioTrack(try #require(player.availableAudioTracks.last))

        try await world.until { world.engine.loadedAssets.count == 2 }
        try await world.streamPlays(at: .seconds(1), of: Self.runtime)

        try await world.until { world.app.trackPreferences.settings.audio == "fra" }
        try await world.until { () async in den.audioLanguage(of: "ana") == "fra" }
    }

    @Test("A transcoded film opens with the subtitle set drawn over it in place of the server's default, and a default image one is asked to stay out of the picture",
          arguments: [(true, [nil, 4]), (false, [nil])] as [(Bool, [Int?])])
    func transcodeOpensOnTheSubtitle(defaultIsImage: Bool, asked: [Int?]) async throws {
        let (den, world, player) = try await openRanByTranscode(Self.settings(subtitles: .language("fr")), subtitles: [
            ServedSubtitle(language: "eng", title: "English", defaultIsImage ? .image : .srt(Self.line), isServerDefault: true),
            ServedSubtitle(language: "fra", title: "French", .srt(Self.line)),
        ])

        try await world.until { player.subtitleRenderer != nil }
        #expect(den.playbackRequests.map(\.subtitleStreamIndex) == asked)
        #expect(player.selectedSubtitleTrack?.languageCode == "fra")
    }

    @Test("On Automatic a transcoded film with a default image subtitle is asked for once, and opens without it")
    func automaticAsksOnce() async throws {
        let (den, _, player) = try await openRanByTranscode(Self.settings(), subtitles: [
            ServedSubtitle(language: "eng", title: "English", .image, isServerDefault: true),
        ])

        #expect(den.playbackRequests.count == 1)
        #expect(player.selectedSubtitleTrack == nil)
    }

    @Test("With subtitles set to Off a transcoded film shows none of the server's, and a default image one is asked to stay out of the picture",
          arguments: [(true, [nil, -1]), (false, [nil])] as [(Bool, [Int?])])
    func transcodeOpensWithSubtitlesOff(defaultIsImage: Bool, asked: [Int?]) async throws {
        let (den, world, player) = try await openRanByTranscode(Self.settings(subtitles: .off), subtitles: [
            ServedSubtitle(language: "eng", title: "English", defaultIsImage ? .image : .srt(Self.line), isServerDefault: true),
        ])

        #expect(den.playbackRequests.map(\.subtitleStreamIndex) == asked)
        #expect(player.selectedSubtitleTrack == nil)
        #expect(den.subtitleRequests.isEmpty)

        // A later audio switch must not hand the choice back to the server.
        await player.selectAudioTrack(try #require(player.availableAudioTracks.last))
        try await world.until { den.playbackRequests.count == asked.count + 1 }
        #expect(den.playbackRequests.last?.subtitleStreamIndex == -1)
    }
}
