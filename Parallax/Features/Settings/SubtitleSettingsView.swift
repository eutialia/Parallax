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
        // is delayed ~0.3s so the lights fade in AFTER the menu's slide-in settles; leaving cancels the
        // `.task`, so a quick in-and-out can't strand the lights on. Fade-out stays immediate.
        .task {
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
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
        #if os(tvOS)
        ForEach(groups) { group in
            SettingsGroup(title: group.title, footer: group.caption) { rows(of: group) }
        }
        Section {
        } footer: {
            Text(Self.footnoteText)
        }
        #else
        VStack(spacing: Space.s22) {
            ForEach(groups) { group in
                VStack(spacing: Space.s8) {
                    SettingsGroup(title: group.title) { rows(of: group) }
                    caption(group.caption)
                }
            }
            caption(Self.footnoteText)
                .padding(.top, Space.s8)
        }
        #endif
    }

    @ViewBuilder
    private func rows(of group: SubtitleOptionGroup) -> some View {
        ForEach(group.options) { option in
            if let swatch = option.swatch {
                colorRow(option, swatch: swatch)
            } else {
                SettingsListRow(
                    title: option.title,
                    accessory: option.isSelected ? .checkmark : .none,
                    action: { onPick(option) }
                )
            }
        }
    }

    /// The one place the scope is stated, now that nothing above it varies: these
    /// lists reach plain subtitles only, and a subtitle that arrived with its own
    /// look keeps it.
    ///
    /// Position is called out on its own because it is the one control that cannot
    /// travel. A plain subtitle inside a network-share file is drawn by the engine,
    /// which takes size, colour, typeface and background from here but has no
    /// placement knob.
    private static let footnoteText = "These settings style plain subtitles. Subtitles that come with their own styling keep it: the colors, sizes and placement stay the creator's, and only the typeface is swapped for one that ships with Parallax. Image subtitles keep their original look. Position applies only where Parallax draws the subtitle itself."

    #if !os(tvOS)
    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.rowSubtitle)
            .foregroundStyle(Color.secondaryLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.headerInset)
    }
    #endif

    /// Color row: a filled swatch in the glyph column (the only control that needs an arbitrary
    /// fill, so it can't go through `SettingsRowLabel`'s tinted glyph), otherwise the exact
    /// grouped-row layout.
    private func colorRow(_ option: SubtitleOption, swatch: SubtitleStyle.RGBA) -> some View {
        Button {
            onPick(option)
        } label: {
            HStack(spacing: Space.s12) {
                Circle()
                    .fill(Color(swatch))
                    .frame(width: 20, height: 20)
                    .overlay(Circle().strokeBorder(Color.separator, lineWidth: 1))
                    #if !os(tvOS)
                    .frame(width: SettingsListRow.glyphColumnWidth, alignment: .center)
                    #endif
                Text(option.title)
                    #if !os(tvOS)
                    .font(.rowBody)
                    .foregroundStyle(Color.label)
                    #endif
                    .lineLimit(1)
                Spacer(minLength: Space.s12)
                if option.isSelected {
                    Image(systemName: "checkmark")
                        #if os(tvOS)
                        .fontWeight(.semibold)
                        #else
                        .font(.rowBody.weight(.semibold))
                        .foregroundStyle(Color.label)
                        #endif
                }
            }
            #if !os(tvOS)
            .padding(.horizontal, SettingsMetrics.rowHInset)
            .padding(.vertical, Space.s12)
            .frame(minHeight: SettingsListRow.rowMinHeight, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            #endif
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(option.isSelected ? .isSelected : [])
        }
        .tvListRowButton()
    }
}
