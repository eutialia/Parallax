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
            VStack(spacing: Space.s18) {
                #if os(tvOS)
                // tvOS has no nav bar, so the form carries its own identity inline, as SMB's does.
                FormIntroHeader(
                    glyph: .symbol(FileServerData.webDAVSystemImage),
                    title: "WebDAV",
                    subtitle: "Connect to a folder on a web server."
                )
                .padding(.bottom, Space.s8)
                #endif

                fieldsSection

                if let error = model.connectionError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Color.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, SettingsMetrics.headerInset)
                }

                connectButton
            }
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
    private var fieldsSection: some View {
        #if os(tvOS)
        CredentialRowList(rows: credentialRows)
        #else
        connectionFieldsSection
        #endif
    }

    #if os(tvOS)
    private var credentialRows: [CredentialRow] {
        @Bindable var model = model
        return [
            CredentialRow(id: "address", title: "Address", placeholder: "https://example.com/dav", text: $model.address, keyboard: .URL),
            CredentialRow(id: "username", title: "Username", placeholder: "Optional", text: $model.username),
            CredentialRow(id: "password", title: "Password", placeholder: "Optional", text: $model.password, isSecure: true),
        ]
    }
    #endif

    #if !os(tvOS)
    private var connectionFieldsSection: some View {
        @Bindable var model = model
        return VStack(spacing: Space.s18) {
            SettingsGroup(title: "Server", footer: serverFooter) {
                CredentialFieldRow(icon: FileServerData.webDAVSystemImage) {
                    TextField("https://example.com/dav", text: $model.address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitChain(.address, focus: $focusedField) { handleSubmit() }
                }
            }
            SettingsGroup(title: "Sign In") {
                CredentialFieldRow(icon: "person") {
                    TextField("Username", text: $model.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitChain(.username, focus: $focusedField) { handleSubmit() }
                }
                CredentialFieldRow(icon: "lock") {
                    HStack {
                        Group {
                            if showPassword { TextField("Password", text: $model.password) }
                            else { SecureField("Password", text: $model.password) }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitChain(.password, focus: $focusedField) { handleSubmit() }
                        PasswordRevealToggle(isRevealed: $showPassword)
                    }
                }
            }
        }
    }

    private var serverFooter: String {
        model.sendsPasswordUnencrypted
            ? "This address uses http, so the password crosses the network unencrypted."
            : "The address of the folder to open. Without https:// or http://, https is used."
    }

    private func handleSubmit() {
        guard model.canConnect else { return }
        model.connect()
    }
    #endif

    // MARK: - Connect button

    /// One button that morphs Connect ⇄ Cancel, for the tvOS focus reason `SMBLoginView` gives.
    private var connectButton: some View {
        Button {
            if model.isConnecting { model.cancelConnect() } else { model.connect() }
        } label: {
            Text(model.isConnecting ? "Cancel" : "Connect")
                .formActionLabel(isWorking: model.isConnecting)
        }
        .formActionButton(.solid)
        .disabled(!model.isConnecting && !model.canConnect)
    }
}
