import Observation
import ParallaxCore
import ParallaxPlayback

/// App-wide subtitle appearance, read by the player overlay and the Settings screen.
///
/// **Client-overlay-only by design.** These values reach the client sidecar renderer
/// (`SubtitleOverlayView` → `ParallaxSubtitles`) — never the engine-native AVKit
/// legible renderer, which has no styling API on iOS. For sidecar tracks the reach is format-aware: SRT/VTT carry no look of
/// their own, so this style owns every field of them; authored ASS/SSA is someone
/// else's typesetting and is never restyled.
@MainActor
@Observable
public final class SubtitlePreferences {
    /// Reverse-DNS key, JSON-encoded into `UserDefaults` like every other setting.
    /// `defaultValue: .standard` means a fresh install renders exactly as before.
    public static let key = SettingKey<SubtitleStyle>(name: "Parallax.subtitleStyle", defaultValue: .standard)

    private let setting: StoredSetting<SubtitleStyle>

    public var style: SubtitleStyle { setting.value }

    init(store: SettingsStore) {
        setting = StoredSetting(Self.key, in: store)
    }

    public func update(_ newStyle: SubtitleStyle) { setting.update(newStyle) }
}
