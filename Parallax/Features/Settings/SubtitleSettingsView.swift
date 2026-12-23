import SwiftUI
import ParallaxFeatures
import ParallaxPlayback

/// The Subtitles menu — a normal pushed screen (slides in like any settings sub-screen) holding the
/// five selection lists. It does NOT draw the preview itself: it just flips `SubtitlePreviewState`
/// on while visible, and the app root fades the floating `SubtitleStageLights` (the dimmed surround
/// + spotlit cue at its true on-screen position) in over everything. So only the subtitle + lights
/// float; the menu stays a regular slide-in.
struct SubtitleSettingsView: View {
    @Environment(SubtitlePreferences.self) private var prefs
    @Environment(SubtitlePreviewState.self) private var preview

    var body: some View {
        SettingsScaffold(showsBrand: false) {
            SubtitleControlsList(groups: prefs.optionGroups, onPick: { prefs.pick($0) })
        }
        .navigationTitle("Subtitles")
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        // Drive the floating preview: lit while this menu is on screen, gone when it leaves. Activation
        // is delayed so the lights fade in AFTER the menu's slide-in settles; leaving cancels the
        // `.task`, so a quick in-and-out can't strand the lights on. Fade-out stays immediate.
        .task {
            guard (try? await Task.sleep(for: StageLights.onset)) != nil else { return }
            preview.activate()
        }
        .onDisappear { preview.deactivate() }
    }
}

/// The subtitle selection lists — Size, Color, Font, Background, Position, each
/// captioned with what it does — plus the closing footnote, which says who the
/// lists reach. A pure view (the groups in, the pick out) so it renders in a
/// `#Preview`.
struct SubtitleControlsList: View {
    let groups: [SubtitleOptionGroup]
    let onPick: (SubtitleOption) -> Void

    var body: some View {
        ForEach(groups) { group in
            SettingsGroup(title: group.title, footer: group.caption) {
                #if os(tvOS)
                // Apple TV's inline picker does not mark the picked row.
                ForEach(group.options) { option in
                    Button { onPick(option) } label: {
                        LabeledContent {
                            if option.isSelected { Image(systemName: "checkmark") }
                        } label: {
                            label(for: option)
                        }
                    }
                    .accessibilityAddTraits(option.isSelected ? .isSelected : [])
                }
                #else
                Picker(group.title, selection: selection(in: group)) {
                    ForEach(group.options) { option in
                        label(for: option).tag(option.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                #endif
            }
        }
        Section {} footer: { Text(Self.footnoteText) }
    }

    private func label(for option: SubtitleOption) -> some View {
        Label {
            Text(option.title).tvRowTitle()
        } icon: {
            if let swatch = option.swatch {
                Circle()
                    .fill(Color(swatch))
                    .frame(width: IconSize.swatch, height: IconSize.swatch)
                    .overlay(Circle().hairline())
            }
        }
    }

    #if !os(tvOS)
    private func selection(in group: SubtitleOptionGroup) -> Binding<SubtitleOption.ID?> {
        Binding {
            group.options.first(where: \.isSelected)?.id
        } set: { id in
            if let option = group.options.first(where: { $0.id == id }) { onPick(option) }
        }
    }
    #endif

    /// The one place the scope is stated, now that nothing above it varies: these
    /// lists reach plain subtitles only, and a subtitle that arrived with its own
    /// look keeps it.
    ///
    /// Position is called out on its own because it is the one control that cannot
    /// travel. A plain subtitle inside a network-share file is drawn by the engine,
    /// which takes size, colour, typeface and background from here but has no
    /// placement knob.
    private static let footnoteText = "These settings style plain subtitles. Subtitles that come with their own styling keep it: the colors, sizes and placement stay the creator’s, and only the typeface is swapped for one that ships with Parallax. Image subtitles keep their original look. Position applies only where Parallax draws the subtitle itself."
}
