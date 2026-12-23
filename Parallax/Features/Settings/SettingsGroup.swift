import SwiftUI

/// A section of a settings page, with the words around it when it has them.
struct SettingsGroup<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        Section {
            content
        } header: {
            if let title { Text(title) }
        } footer: {
            if let footer { Text(footer) }
        }
    }
}

/// Why a form's last attempt failed.
struct SettingsFormError: View {
    let message: String
    init(_ message: String) { self.message = message }

    var body: some View {
        Section {} footer: {
            Text(message).foregroundStyle(Color.destructive)
        }
    }
}
