import Observation
import ParallaxCore
import ParallaxJellyfin
import ParallaxPlayback

public nonisolated struct TrackSettings: Codable, Hashable, Sendable {
    /// What a track switched in the player does to the languages the next video opens on.
    public enum Rule: String, Codable, Sendable {
        case lastUsed
        case fixed
    }

    public enum Subtitles: Codable, Hashable, Sendable {
        /// What the Jellyfin account or the file chooses.
        case automatic
        case off
        case language(String)
    }

    public var rule: Rule = .lastUsed
    /// Nil leaves the track to the Jellyfin account or the file.
    public var audio: String?
    public var subtitles: Subtitles = .automatic
    /// Whether the Jellyfin accounts get the languages too, for the other apps that read them.
    public var savesToJellyfin = true

    public init() {}

    /// The track the audio language asks for: nil on Automatic, or when no track this device can
    /// decode is in it.
    func audioTrack(among tracks: [AudioTrack]) -> AudioTrack? {
        tracks.first { !$0.isUnsupported && TrackLanguage.matches($0.languageCode, audio) }
    }

    /// The subtitle the subtitle language asks for: nil when no subtitle is in it. The language in
    /// another script is still the language. A forced subtitle is no answer, nor is one that costs
    /// a re-encode of the video.
    func subtitleTrack(among tracks: [SubtitleTrack]) -> SubtitleTrack? {
        guard case .language(let language) = subtitles else { return nil }
        let matching = tracks.filter {
            !$0.isForced && !$0.isBurnedIn && TrackLanguage.matches($0.languageCode, language)
        }
        return matching.first { TrackLanguage.isSame($0.languageCode, language) } ?? matching.first
    }
}

@MainActor
@Observable
public final class TrackPreferences {
    public static let key = SettingKey<TrackSettings>(name: "Parallax.trackSettings", defaultValue: TrackSettings())

    private let setting: StoredSetting<TrackSettings>
    private let saveToAccounts: @Sendable (TrackSelectionUpdate) async -> Void
    /// Each save reads an account's settings and writes them back whole, so two at once would lose
    /// one.
    private var saves: Task<Void, Never>?

    public var settings: TrackSettings { setting.value }

    public init(store: SettingsStore, saveToAccounts: @escaping @Sendable (TrackSelectionUpdate) async -> Void) {
        setting = StoredSetting(Self.key, in: store)
        self.saveToAccounts = saveToAccounts
    }

    /// The audio track switched to in the player is playing.
    func switched(toAudio track: AudioTrack) {
        guard settings.rule == .lastUsed, let language = Self.named(track.languageCode) else { return }
        change { $0.audio = language }
    }

    /// The subtitle switched to in the player is on screen; nil is Off.
    func switched(toSubtitles track: SubtitleTrack?) {
        guard settings.rule == .lastUsed else { return }
        guard let track else { return change { $0.subtitles = .off } }
        guard let language = Self.named(track.languageCode) else { return }
        change { $0.subtitles = .language(language) }
    }

    /// A track's language when its tag names one: "und" does not.
    private static func named(_ language: String?) -> String? {
        TrackDisplay.languageName(language) == nil ? nil : language
    }

    func change(_ edit: (inout TrackSettings) -> Void) {
        let old = settings
        var new = old
        edit(&new)
        setting.update(new)
        guard new.savesToJellyfin else { return }
        // Turning the switch on hands over the languages picked so far. Automatic is not one: an
        // account's own language is only cleared by a change to Automatic.
        let turnedOn = !old.savesToJellyfin
        if new.audio != old.audio || turnedOn && new.audio != nil {
            save(.audio(languageCode: new.audio))
        }
        if new.subtitles != old.subtitles || turnedOn && new.subtitles != .automatic {
            switch new.subtitles {
            case .automatic: save(.subtitles(languageCode: nil))
            case .off: save(.subtitlesOff)
            case .language(let language): save(.subtitles(languageCode: language))
            }
        }
    }

    private func save(_ update: TrackSelectionUpdate) {
        let previous = saves
        saves = Task { [saveToAccounts] in
            await previous?.value
            await saveToAccounts(update)
        }
    }
}
