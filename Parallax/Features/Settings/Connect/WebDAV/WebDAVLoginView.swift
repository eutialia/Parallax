import SwiftUI
import ParallaxJellyfin
import ParallaxFeatures

/// Add-WebDAV-server form: collects the address and an account, signs in by listing the folders
/// at that address, then hands off to `WebDAVFolderSelectionView` to pick which folders become
/// libraries. The SMB form's shape (`SMBLoginView`) without its LAN discovery: a WebDAV server
/// announces nothing.
struct WebDAVLoginView: View {
    var onAdded: () -> Void

    /// The add-server flow, shared with the pushed folder picker.
    @State private var model: WebDAVAddServerModel
    #if !os(tvOS)
    @State private var showPassword = false
    @FocusState private var focusedField: Field?
    private enum Field: CaseIterable { case address, username, password }
    #endif

    init(app: AppModel, onAdded: @escaping () -> Void) {
        _model = State(initialValue: app.makeWebDAVAddServer())
        self.onAdded = onAdded
    }

    var body: some View {
        @Bindable var model = model
        SettingsScaffold(showsBrand: false) {
            SettingsFormStack {
                connectionFieldsSection

                if let error = model.connectionError {
                    SettingsFormError(error)
                }

                connectButton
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
            WebDAVFolderSelectionView(model: model, onAdded: onAdded)
                .tvHidesTabSidebar()
        }
    }

    // MARK: - Fields

    @ViewBuilder
    private var connectionFieldsSection: some View {
        @Bindable var model = model
        SettingsFormStack {
            SettingsGroup(title: "Server", footer: model.serverFooter) {
                #if os(tvOS)
                CredentialRowList(rows: [
                    CredentialRow(id: "address", title: "Address", placeholder: "https://example.com/dav", text: $model.address, keyboard: .URL),
                ])
                #else
                CredentialFieldRow(icon: FileServerData.webDAVSystemImage) {
                    TextField("https://example.com/dav", text: $model.address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitChain(.address, focus: $focusedField) { model.submitIfReady() }
                }
                #endif
            }
            SettingsGroup(title: "Sign In") {
                #if os(tvOS)
                CredentialRowList(rows: [
                    CredentialRow(id: "username", title: "Username", placeholder: "Optional", text: $model.username),
                    CredentialRow(id: "password", title: "Password", placeholder: "Optional", text: $model.password, isSecure: true),
                ])
                #else
                CredentialFieldRow(icon: "person") {
                    TextField("Username", text: $model.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitChain(.username, focus: $focusedField) { model.submitIfReady() }
                }
                CredentialFieldRow(icon: "lock") {
                    HStack {
                        Group {
                            if showPassword { TextField("Password", text: $model.password) }
                            else { SecureField("Password", text: $model.password) }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitChain(.password, focus: $focusedField) { model.submitIfReady() }
                        PasswordRevealToggle(isRevealed: $showPassword)
                    }
                }
                #endif
            }
        }
    }

    // MARK: - Connect button

    /// One button that morphs Connect ⇄ Cancel, for the tvOS focus reason `SMBLoginView` gives.
    private var connectButton: some View {
        Button(action: model.primaryAction) {
            Text(model.primaryTitle)
                .formActionLabel(isWorking: model.isConnecting)
        }
        .formActionButton(.solid)
        .disabled(!model.isPrimaryEnabled)
    }
}
