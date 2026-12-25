import Foundation
import ParallaxCore

public nonisolated struct TrackPreferenceOption: SettingsOption, Sendable {
    public let title: String
    public let isSelected: Bool
    let picks: TrackSettings

    public var id: String { title }
}

public nonisolated struct TrackPreferenceGroup: Identifiable, Sendable {
    public let title: String?
    public let footer: String?
    public let options: [TrackPreferenceOption]

    public var id: String { title ?? "" }
}

public nonisolated enum TrackLanguageSetting: Hashable, Sendable, CaseIterable, Identifiable {
    case audio
    case subtitles

    public var id: Self { self }

    public var rowTitle: String {
        switch self {
        case .audio: "Audio"
        case .subtitles: "Subtitles"
        }
    }

    public var title: String {
        switch self {
        case .audio: "Audio Language"
        case .subtitles: "Subtitle Language"
        }
    }

    public var systemImage: String {
        switch self {
        case .audio: "waveform"
        case .subtitles: "captions.bubble"
        }
    }
}

extension TrackPreferences {
    public nonisolated static let title = "Playback"

    public func value(of setting: TrackLanguageSetting) -> String {
        groups(for: setting).flatMap(\.options).first(where: \.isSelected)?.title ?? ""
    }

    public func pick(_ option: TrackPreferenceOption) {
        change { $0 = option.picks }
    }

    public var ruleGroup: TrackPreferenceGroup {
        TrackPreferenceGroup(
            title: "New Videos Open On",
            footer: settings.rule == .lastUsed
                ? "Switching audio or subtitles in the player changes the languages above for the next video."
                : "Switching audio or subtitles in the player lasts for that video only.",
            options: [
                option("Last Used Languages") { $0.rule = .lastUsed },
                option("Always These Languages") { $0.rule = .fixed },
            ]
        )
    }

    public nonisolated static let jellyfinTitle = "Save to Jellyfin"

    public var jellyfinFooter: String {
        settings.savesToJellyfin
            ? "Your Jellyfin accounts get these languages too, so other Jellyfin apps open on them."
            : "These languages stay on this device. Other Jellyfin apps keep their own."
    }

    public func toggleSavesToJellyfin() {
        change { $0.savesToJellyfin.toggle() }
    }

    public func groups(for setting: TrackLanguageSetting) -> [TrackPreferenceGroup] {
        switch setting {
        case .audio:
            [
                TrackPreferenceGroup(
                    title: nil,
                    footer: "Automatic plays the track your Jellyfin account or the file chooses. So does a video without the language you pick.",
                    options: [option("Automatic") { $0.audio = nil }]
                ),
                TrackPreferenceGroup(
                    title: "Languages", footer: nil,
                    options: Self.languageRows(Self.spoken, keeping: settings.audio).map { tag, name in
                        option(name) { $0.audio = tag }
                    }
                ),
            ]
        case .subtitles:
            [
                TrackPreferenceGroup(
                    title: nil,
                    footer: "Automatic shows the subtitles your Jellyfin account or the file chooses. So does a video without the language you pick.",
                    options: [
                        option("Automatic") { $0.subtitles = .automatic },
                        option("Off") { $0.subtitles = .off },
                    ]
                ),
                TrackPreferenceGroup(
                    title: "Languages", footer: nil,
                    options: Self.languageRows(Self.written, keeping: {
                        if case .language(let tag) = settings.subtitles { tag } else { nil }
                    }()).map { tag, name in
                        option(name) { $0.subtitles = .language(tag) }
                    }
                ),
            ]
        }
    }

    private func option(_ title: String, _ edit: (inout TrackSettings) -> Void) -> TrackPreferenceOption {
        var picked = settings
        edit(&picked)
        return TrackPreferenceOption(title: title, isSelected: picked == settings, picks: picked)
    }

    private nonisolated static let common = [
        "ar", "bg", "ca", "cs", "da", "de", "el", "en", "es", "fa", "fi", "fr", "he", "hi", "hr", "hu", "id", "it",
        "ja", "ko", "ms", "nl", "no", "pl", "pt", "ro", "ru", "sk", "sr", "sv", "ta", "te", "th", "tr", "uk", "vi",
    ]
    private nonisolated static let spoken = common + ["zh", "yue"]
    private nonisolated static let written = common + ["zh-Hans", "zh-Hant"]

    /// The listed languages by name, with `saved` in place of the row that reads the same: a track
    /// picked in the player is saved by the tag it carried ("eng" for "en", "cmn" for "zh"), or in
    /// a language not listed.
    private nonisolated static func languageRows(_ listed: [String], keeping saved: String?) -> [(tag: String, name: String)] {
        let named = { (tag: String) in (tag: tag, name: TrackDisplay.languageName(tag) ?? tag) }
        let kept = saved.map(named)
        return (listed.map(named).filter { $0.name != kept?.name } + [kept].compactMap(\.self))
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }
}
