import SwiftUI
import ParallaxFeatures

/// Picks which of a new server's shares or folders become libraries, once connecting listed them.
/// Confirming saves the server with the picked ones.
struct LibraryPickerView: View {
    /// What the server calls them: "Shares", "Folders".
    let noun: String
    let systemImage: String
    let rows: [ShareRow]
    let onToggle: (String) -> Void
    let saveError: String?
    let addTitle: String
    let isSaving: Bool
    let canSave: Bool
    let onSave: () -> Void

    var body: some View {
        SettingsScaffold(showsBrand: false) {
            SettingsGroup(title: noun) {
                ForEach(rows) { row in
                    LibraryToggle(row: row) { onToggle(row.name) }
                }
            }

            if let saveError { SettingsFormError(saveError) }

            SettingsGroup {
                FormButton(title: addTitle, isWorking: isSaving, action: onSave)
                    .disabled(!canSave)
            }
        } header: {
            // iOS names the task in its bar.
            #if os(tvOS)
            FormIntroHeader(
                glyph: .symbol(systemImage), title: "Choose \(noun)",
                subtitle: "Select one or more \(noun.lowercased()) to add as libraries."
            )
            #endif
        }
        .navigationTitle("Choose \(noun)")
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// The switch for one share or folder, here and in the server's settings.
struct LibraryToggle: View {
    let row: ShareRow
    let onToggle: () -> Void

    var body: some View {
        SettingsToggle(
            systemImage: row.isUnavailable ? "externaldrive.badge.xmark" : "externaldrive",
            title: row.name, subtitle: row.subtitle, isOn: row.isSelected, onToggle: onToggle
        )
    }
}

#if DEBUG
#Preview("Library picker", arguments: [ColorScheme.dark, .light]) { scheme in
    NavigationStack {
        LibraryPickerView(
            noun: "Shares", systemImage: "externaldrive.badge.wifi",
            rows: [
                ShareRow(name: "Backups", subtitle: nil, isSelected: false, isUnavailable: false),
                ShareRow(name: "Media", subtitle: "Movies & TV", isSelected: true, isUnavailable: false),
                ShareRow(name: "OldArchive", subtitle: "Unavailable on server", isSelected: true, isUnavailable: true),
            ],
            onToggle: { _ in }, saveError: nil, addTitle: "Add 2 Shares", isSaving: false, canSave: true, onSave: {}
        )
    }
    .screenFloor()
    #if !os(tvOS)
    .tint(Color.label)
    #endif
    .preferredColorScheme(scheme)
}
#endif
