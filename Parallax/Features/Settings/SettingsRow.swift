import SwiftUI

/// What a settings row says: a symbol, a title, and a second line or a value. The link, button or
/// switch around it is the system's, and so are the row's height, chevron, color and focus.
///
/// Apple TV has one line and no symbol, as in its own Settings: what stands under the title on
/// iPhone and iPad goes to the trailing edge there.
struct SettingsRow: View {
    var systemImage: String? = nil
    /// A template asset in place of the symbol: `JellyfinGlyph`.
    var image: String? = nil
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var role: ButtonRole? = nil

    var body: some View {
        LabeledContent {
            if let trailing {
                Text(trailing)
                    #if os(tvOS)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    #endif
            }
        } label: {
            #if os(tvOS)
            Text(title).lineLimit(1).tvRowTitle(role: role).layoutPriority(1)
            #else
            SettingsRowLabel(systemImage: systemImage, image: image, title: title, subtitle: subtitle)
            #endif
        }
    }

    private var trailing: String? {
        #if os(tvOS)
        value ?? subtitle
        #else
        value
        #endif
    }
}

#if !os(tvOS)
/// The leading part of a row: its symbol, and its title over a second line.
private struct SettingsRowLabel: View {
    var systemImage: String?
    var image: String?
    let title: String
    let subtitle: String?

    var body: some View {
        if let image {
            Label { words } icon: { TemplateGlyph(name: image, size: IconSize.row) }
        } else if let systemImage {
            Label { words } icon: { Image(systemName: systemImage) }
        } else {
            words
        }
    }

    @ViewBuilder
    private var words: some View {
        Text(title)
        if let subtitle { Text(subtitle) }
    }
}
#endif

extension SettingsRow {
    /// Apple TV's one line has no room for a server's address.
    static func serverSubtitle(full: String, short: String) -> String {
        #if os(tvOS)
        short
        #else
        full
        #endif
    }
}

/// A row that does something when pressed.
struct SettingsButton: View {
    let systemImage: String
    let title: String
    var value: String? = nil
    var role: ButtonRole? = nil
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(role: role) { action() } label: {
            SettingsRow(systemImage: systemImage, title: title, value: value, role: role)
                #if !os(tvOS)
                .foregroundStyle(color, Color.secondaryLabel)
                #endif
        }
        #if !os(tvOS)
        .listItemTint(.fixed(color))
        #endif
    }

    #if !os(tvOS)
    /// The app's tint is the label color, so a list neither dims a disabled button nor colors a
    /// destructive one's symbol.
    private var color: Color {
        if !isEnabled { Color.tertiaryLabel } else if role == .destructive { Color.destructive } else { Color.label }
    }
    #endif
}

/// A row that switches something a model owns: the switch shows what the model says after the press.
struct SettingsToggle: View {
    var systemImage: String? = nil
    let title: String
    var subtitle: String? = nil
    let isOn: Bool
    let onToggle: () -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in onToggle() })) {
            #if os(tvOS)
            SettingsRow(title: title, subtitle: subtitle)
            #else
            SettingsRowLabel(systemImage: systemImage, title: title, subtitle: subtitle)
            #endif
        }
        // The app's tint is white in dark mode, which would hide the white knob. On Apple TV the
        // tint colors the title.
        #if !os(tvOS)
        .tint(Color.ok)
        #endif
    }
}

#if DEBUG
#Preview("Settings rows", arguments: [ColorScheme.dark, .light]) { scheme in
    NavigationStack {
        SettingsScaffold(showsBrand: false) {
            SettingsGroup(title: "Links", footer: "What the section is about.") {
                NavigationLink(value: 1) {
                    SettingsRow(image: "JellyfinGlyph", title: "home-jellyfin", subtitle: "Jellyfin · jellyfin.example.lan")
                }
                NavigationLink(value: 2) {
                    SettingsRow(systemImage: "books.vertical", title: "Visible Libraries", value: "4 of 6")
                }
                NavigationLink(value: 3) { SettingsRow(title: "libsmb2", subtitle: "LGPL-2.1") }
            }
            SettingsGroup(title: "Values and buttons") {
                SettingsRow(systemImage: "globe", title: "Address", value: "jellyfin.example.lan")
                SettingsButton(systemImage: "plus", title: "Add Server") {}
                SettingsButton(systemImage: "trash", title: "Remove Server", role: .destructive) {}
            }
            SettingsGroup(title: "Switches") {
                SettingsToggle(systemImage: "externaldrive", title: "Media", subtitle: "Movies & TV", isOn: true) {}
                SettingsToggle(systemImage: "externaldrive", title: "Backups", isOn: false) {}
                SettingsToggle(systemImage: "externaldrive.badge.xmark", title: "OldArchive", subtitle: "Unavailable on server", isOn: true) {}
            }
        }
    }
    .screenFloor()
    #if !os(tvOS)
    .tint(Color.label)
    #endif
    .preferredColorScheme(scheme)
}
#endif
