import SwiftUI
import ParallaxJellyfin
import ParallaxFeatures

/// Add-WebDAV-server form: collects the address and an account, signs in by listing the folders
/// at that address, then hands off to `LibraryPickerView` to pick which folders become
/// libraries. The SMB form's shape (`SMBLoginView`) without its LAN discovery: a WebDAV server
/// announces nothing.
struct WebDAVLoginView: View {
    var onAdded: () -> Void

    /// The add-server flow, shared with the pushed folder picker.
    @State private var model: WebDAVAddServerModel

    init(app: AppModel, onAdded: @escaping () -> Void) {
        _model = State(initialValue: app.makeWebDAVAddServer())
        self.onAdded = onAdded
    }

    var body: some View {
        @Bindable var model = model
        SettingsScaffold(showsBrand: false) {
            CredentialForm(
                server: CredentialSection(title: "Server", footer: model.serverFooter, fields: [
                    CredentialField(
                        title: "Address", placeholder: "https://example.com/dav", text: $model.address,
                        keyboard: .URL, textContentType: .URL
                    ),
                ]),
                account: CredentialSection(title: "Sign In", fields: [
                    CredentialField(title: "Username", placeholder: "Optional", text: $model.username),
                    CredentialField(title: "Password", placeholder: "Optional", text: $model.password, isSecure: true),
                ]),
                onSubmit: model.submitIfReady
            )

            if let error = model.connectionError { SettingsFormError(error) }

            SettingsGroup {
                // One button that turns into Cancel, for the focus reason `SMBLoginView` gives.
                FormButton(title: model.primaryTitle, isWorking: model.isConnecting, action: model.primaryAction)
                    .disabled(!model.isPrimaryEnabled)
            }
        } header: {
            // iOS names the task in its bar.
            #if os(tvOS)
            FormIntroHeader(
                glyph: .symbol(FileServerData.webDAVSystemImage),
                title: "WebDAV",
                subtitle: "Connect to a folder on a web server."
            )
            #endif
        }
        // A full reset on leaving, for the latched-spinner reason `SMBLoginView` gives.
        .onDisappear { model.cancelConnect() }
        .navigationDestination(isPresented: $model.showFolderSelector) {
            LibraryPickerView(
                noun: "Folders", systemImage: FileServerData.webDAVSystemImage, rows: model.folderRows,
                onToggle: model.toggleFolder, saveError: model.saveError, addTitle: model.addButtonTitle,
                isSaving: model.isSaving, canSave: model.canSave,
                onSave: { Task { if await model.save() { onAdded() } } }
            )
            .tvHidesTabSidebar()
        }
    }
}
