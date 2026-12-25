import SwiftUI
import ParallaxCore
import ParallaxFeatures

struct PlaybackSettingsView: View {
    let preferences: TrackPreferences
    let offersJellyfinSave: Bool

    var body: some View {
        SettingsScaffold {
            SettingsGroup(title: "Languages") {
                ForEach(TrackLanguageSetting.allCases) { setting in
                    NavigationLink(value: SettingsView.Route.trackLanguage(setting)) {
                        SettingsRow(systemImage: setting.systemImage, title: setting.rowTitle, value: preferences.value(of: setting))
                    }
                }
            }
            SettingsOptionGroup(
                title: preferences.ruleGroup.title, footer: preferences.ruleGroup.footer,
                options: preferences.ruleGroup.options, onPick: preferences.pick
            )
            if offersJellyfinSave {
                SettingsGroup(footer: preferences.jellyfinFooter) {
                    SettingsToggle(
                        title: TrackPreferences.jellyfinTitle, isOn: preferences.settings.savesToJellyfin,
                        onToggle: preferences.toggleSavesToJellyfin
                    )
                }
            }
        }
        .navigationTitle(TrackPreferences.title)
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

struct TrackLanguageView: View {
    let setting: TrackLanguageSetting
    let preferences: TrackPreferences

    var body: some View {
        SettingsScaffold {
            ForEach(preferences.groups(for: setting)) { group in
                SettingsOptionGroup(
                    title: group.title, footer: group.footer, options: group.options, onPick: preferences.pick
                )
            }
        }
        .navigationTitle(setting.title)
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

#if DEBUG
private struct PlaybackSettingsPreview: View {
    @State private var preferences = TrackPreferences(store: SettingsStore(defaults: UserDefaults(suiteName: "PlaybackSettingsPreview")!)) { _ in }
    var setting: TrackLanguageSetting?

    var body: some View {
        NavigationStack {
            if let setting {
                TrackLanguageView(setting: setting, preferences: preferences)
            } else {
                PlaybackSettingsView(preferences: preferences, offersJellyfinSave: true)
            }
        }
        .screenFloor()
        #if !os(tvOS)
        .tint(Color.label)
        #endif
        .preferredColorScheme(.dark)
    }
}

#Preview("Playback") { PlaybackSettingsPreview() }
#Preview("Subtitle language") { PlaybackSettingsPreview(setting: .subtitles) }
#endif
