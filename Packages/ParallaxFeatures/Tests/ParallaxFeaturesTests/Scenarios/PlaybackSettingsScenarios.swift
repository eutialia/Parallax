import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// What the Playback settings page and its two language lists say, and what they save.
@MainActor
@Suite("Playback settings page", .timeLimit(.minutes(1)))
struct PlaybackSettingsScenarios {
    private static func marked(_ prefs: TrackPreferences, _ setting: TrackLanguageSetting) -> [String] {
        marked(prefs.groups(for: setting).flatMap(\.options))
    }

    /// Read as the lists draw them, by what every settings option shares.
    private static func marked(_ options: [some SettingsOption]) -> [String] {
        options.filter(\.isSelected).map(\.title)
    }

    private static func pick(_ title: String, for setting: TrackLanguageSetting, on prefs: TrackPreferences) throws {
        prefs.pick(try #require(prefs.groups(for: setting).flatMap(\.options).first { $0.title == title }))
    }

    @Test("A fresh install's page has audio and subtitles on Automatic, new videos on the last used languages, and saving to Jellyfin on")
    func freshInstall() async throws {
        let world = try await AppWorld.launch()
        let prefs = world.app.trackPreferences

        #expect(TrackPreferences.title == "Playback")
        #expect(TrackLanguageSetting.allCases.map(\.rowTitle) == ["Audio", "Subtitles"])
        #expect(TrackLanguageSetting.allCases.map(\.title) == ["Audio Language", "Subtitle Language"])
        #expect(TrackLanguageSetting.allCases.map(\.systemImage) == ["waveform", "captions.bubble"])
        #expect(TrackLanguageSetting.allCases.map { prefs.value(of: $0) } == ["Automatic", "Automatic"])
        #expect(prefs.ruleGroup.title == "New Videos Open On")
        #expect(prefs.ruleGroup.options.map(\.title) == ["Last Used Languages", "Always These Languages"])
        #expect(prefs.ruleGroup.options.map(\.isSelected) == [true, false])
        #expect(prefs.ruleGroup.footer == "Switching audio or subtitles in the player changes the languages above for the next video.")
        #expect(TrackPreferences.jellyfinTitle == "Save to Jellyfin")
        #expect(prefs.settings.savesToJellyfin)
        #expect(prefs.jellyfinFooter == "Your Jellyfin accounts get these languages too, so other Jellyfin apps open on them.")
    }

    @Test("The audio list offers Automatic and the languages by name; the subtitle list offers Off as well, and Chinese in both scripts")
    func lists() async throws {
        let prefs = try await AppWorld.launch().app.trackPreferences
        let name = { try #require(TrackDisplay.languageName($0)) }

        let audio = prefs.groups(for: .audio)
        let subtitles = prefs.groups(for: .subtitles)

        #expect(audio.map(\.title) == [nil, "Languages"])
        #expect(audio.map(\.footer) == [
            "Automatic plays the track your Jellyfin account or the file chooses. So does a video without the language you pick.", nil,
        ])
        #expect(audio[0].options.map(\.title) == ["Automatic"])
        #expect(subtitles[0].options.map(\.title) == ["Automatic", "Off"])
        #expect(subtitles[0].footer == "Automatic shows the subtitles your Jellyfin account or the file chooses. So does a video without the language you pick.")
        let spoken = audio[1].options.map(\.title)
        let written = subtitles[1].options.map(\.title)
        #expect(try Set(spoken).isSuperset(of: ["en", "ja", "zh", "yue"].map(name)))
        #expect(try Set(written).isSuperset(of: ["en", "ja", "zh-Hans", "zh-Hant"].map(name)))
        #expect(spoken == spoken.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    @Test("Languages and the choice picked on the page are marked alone in their lists, read on the page's rows, and are kept across a relaunch")
    func picksAreKept() async throws {
        let world = try await AppWorld.launch()
        let prefs = world.app.trackPreferences
        let japanese = try #require(TrackDisplay.languageName("ja"))

        try Self.pick(japanese, for: .audio, on: prefs)
        try Self.pick("Off", for: .subtitles, on: prefs)
        prefs.pick(try #require(prefs.ruleGroup.options.last))
        prefs.toggleSavesToJellyfin()

        #expect(Self.marked(prefs, .audio) == [japanese])
        #expect(Self.marked(prefs, .subtitles) == ["Off"])
        #expect(prefs.ruleGroup.options.map(\.isSelected) == [false, true])
        #expect(prefs.ruleGroup.footer == "Switching audio or subtitles in the player lasts for that video only.")
        #expect(prefs.jellyfinFooter == "These languages stay on this device. Other Jellyfin apps keep their own.")
        try await world.until { () async in world.persistedTrackSettings == prefs.settings }

        await world.relaunch()
        try await world.until { TrackLanguageSetting.allCases.map { world.app.trackPreferences.value(of: $0) } == [japanese, "Off"] }
        #expect(world.app.trackPreferences.settings == prefs.settings)
    }

    /// A pick in the player saves the tag its track carried, which is seldom the list's own.
    @Test("A saved language is marked on its own row whatever dialect it was saved in, and gets a row when the list has none",
          arguments: [("eng", "en", 0), ("ger", "de", 0), ("wel", "cy", 1), ("cmn", "zh", 0)])
    func savedDialects(saved: String, listed: String, added: Int) async throws {
        var settings = TrackSettings()
        settings.audio = saved
        settings.subtitles = .language(saved)
        let count = try await AppWorld.launch().app.trackPreferences.groups(for: .audio)[1].options.count
        let world = try await AppWorld.launch(savedSettings: [TrackPreferences.key.name: try JSONEncoder().encode(settings)])
        let prefs = world.app.trackPreferences
        try await world.until { prefs.settings == settings }

        #expect(Self.marked(prefs, .audio) == [TrackDisplay.languageName(listed)])
        #expect(Self.marked(prefs, .subtitles) == [TrackDisplay.languageName(listed)])
        #expect(prefs.groups(for: .audio)[1].options.count == count + added)
    }

    @Test("The page offers to save to Jellyfin only while a Jellyfin server is signed in", arguments: [true, false])
    func jellyfinSwitchNeedsAServer(signedIn: Bool) async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(
            signedIn: signedIn ? [(den, "ana")] : [], savedSMB: [(AppWorld.smbServer, "hunter2")])

        #expect(SettingsViewModel(app: world.app).offersJellyfinSave == signedIn)
    }

    @Test("A language changed on the page is saved to every signed-in Jellyfin account; Off turns their subtitles off, and Automatic clears the language")
    func savedToEveryAccount() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").subtitleLanguage("eng", for: "ana")
        let attic = FakeJellyfinServer(name: "Attic").user("bo")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        let prefs = world.app.trackPreferences
        let japanese = try #require(TrackDisplay.languageName("ja"))

        try Self.pick(japanese, for: .audio, on: prefs)
        try Self.pick(try #require(TrackDisplay.languageName("zh-Hans")), for: .subtitles, on: prefs)
        try await world.until { () async in
            [den.subtitleLanguage(of: "ana"), attic.subtitleLanguage(of: "bo")] == ["zh-Hans", "zh-Hans"]
        }
        #expect([den.audioLanguage(of: "ana"), attic.audioLanguage(of: "bo")] == ["jpn", "jpn"])

        try Self.pick("Off", for: .subtitles, on: prefs)
        try Self.pick("Automatic", for: .audio, on: prefs)
        try await world.until { () async in
            [den.subtitleMode(of: "ana")?.rawValue, attic.subtitleMode(of: "bo")?.rawValue] == ["None", "None"]
                && [den.audioLanguage(of: "ana"), attic.audioLanguage(of: "bo")] == [nil, nil]
        }

        try Self.pick("Automatic", for: .subtitles, on: prefs)
        try await world.until { () async in
            [den.subtitleMode(of: "ana")?.rawValue, attic.subtitleMode(of: "bo")?.rawValue] == ["Default", "Default"]
        }
        #expect([den.subtitleLanguage(of: "ana"), attic.subtitleLanguage(of: "bo")] == [nil, nil])
    }

    @Test("Turning on saving to Jellyfin hands over subtitles set to Off, and leaves the account's audio language alone while audio is on Automatic")
    func turningTheSaveOnHandsOverSubtitles() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").audioSettings(language: "fra", for: "ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let prefs = world.app.trackPreferences
        prefs.toggleSavesToJellyfin()
        try Self.pick("Off", for: .subtitles, on: prefs)

        prefs.toggleSavesToJellyfin()

        try await world.until { () async in den.subtitleMode(of: "ana")?.rawValue == "None" }
        #expect(den.configurationWrites == 1)
        #expect(den.audioLanguage(of: "ana") == "fra")
    }

    @Test("With saving to Jellyfin off a change leaves the account alone; turning it on hands over the languages picked, and not an Automatic")
    func turningTheSaveOnHandsOver() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").subtitleLanguage("eng", for: "ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let prefs = world.app.trackPreferences
        prefs.toggleSavesToJellyfin()

        try Self.pick(try #require(TrackDisplay.languageName("ja")), for: .audio, on: prefs)
        // A write sent anyway would be a beat behind.
        try await Task.sleep(for: .seconds(0.3))
        #expect(den.configurationReads == 0)

        prefs.toggleSavesToJellyfin()
        try await world.until { () async in den.audioLanguage(of: "ana") == "jpn" }
        try await Task.sleep(for: .seconds(0.3))
        #expect(den.configurationWrites == 1)
        #expect(den.subtitleLanguage(of: "ana") == "eng")
    }

    @Test("An account signed in to later gets the languages picked before, by password or by Quick Connect, and one signed in with saving off gets nothing", arguments: [true, false])
    func laterSignInGetsTheLanguages(saves: Bool) async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let attic = FakeJellyfinServer(name: "Attic").user("bo")
        var picked = TrackSettings()
        (picked.audio, picked.subtitles, picked.savesToJellyfin) = ("ja", .off, saves)
        let world = try await AppWorld.launch(savedSettings: [TrackPreferences.key.name: try JSONEncoder().encode(picked)])
        try await world.until { world.app.trackPreferences.settings == picked }

        let login = LoginViewModel(app: world.app)
        login.serverURLInput = den.url.absoluteString
        login.username = "ana"
        login.password = "hunter2"
        await login.submit()
        let quickConnect = login.makeQuickConnectModel()
        let pairing = Task { await quickConnect.consume(serverURLInput: attic.url.absoluteString) }
        try await world.until { quickConnect.uiState == .showingCode("100001") }
        try await world.clock.waitForSleep(dueIn: .seconds(5))
        attic.approveQuickConnect(code: "100001", as: "bo")
        world.clock.advance(by: .seconds(5))
        await pairing.value

        guard saves else {
            // A write sent anyway would be a beat behind.
            try await Task.sleep(for: .seconds(0.3))
            #expect(den.configurationReads == 0)
            #expect(attic.configurationReads == 0)
            return
        }
        try await world.until { () async in
            [den.subtitleMode(of: "ana")?.rawValue, attic.subtitleMode(of: "bo")?.rawValue] == ["None", "None"]
        }
        #expect([den.audioLanguage(of: "ana"), attic.audioLanguage(of: "bo")] == ["jpn", "jpn"])
    }

    @Test("A server that does not answer holds up only its own account: the others get every language picked meanwhile")
    func silentServerHoldsUpOnlyItself() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let attic = FakeJellyfinServer(name: "Attic").user("bo")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        let prefs = world.app.trackPreferences
        den.holdResponses()

        try Self.pick(try #require(TrackDisplay.languageName("ja")), for: .audio, on: prefs)
        try Self.pick("Off", for: .subtitles, on: prefs)

        try await world.until { () async in attic.subtitleMode(of: "bo")?.rawValue == "None" }
        #expect(attic.audioLanguage(of: "bo") == "jpn")
        #expect(den.audioLanguage(of: "ana") == nil)

        den.releaseResponses()
        try await world.until { () async in den.subtitleMode(of: "ana")?.rawValue == "None" }
        #expect(den.audioLanguage(of: "ana") == "jpn")
    }
}
