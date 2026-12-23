import SwiftUI
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxFeatures

/// Re-enter the password for a file server that is ALREADY configured — the file-server twin of
/// Jellyfin's "Sign In Again". Reached from the two places a saved password stops working: the Settings share
/// list and the browse wall's share-root failure.
///
/// Deliberately a single field. The row already knows the host, the account, the domain and the
/// selected shares (all persisted); only the secret is missing, so asking for anything else would be
/// asking the user to re-type what the screen is showing them. The server identity renders read-only
/// above the field for context.
///
/// Verification runs before anything is written; see `FilePasswordRecoveryModel`.
struct FilePasswordRecoveryView: View {
    @State private var model: FilePasswordRecoveryModel

    /// `onRecovered` runs after the new password verified and was stored — the host reloads
    /// whatever it was doing (the share list, the browse level) and pops this screen.
    init(app: AppModel, id: ServerID, data: FileServerData, onRecovered: @escaping () -> Void) {
        _model = State(initialValue: app.makePasswordRecovery(id: id, data: data, onRecovered: onRecovered))
    }

    var body: some View {
        @Bindable var model = model
        SettingsScaffold(showsBrand: false) {
            SettingsGroup(title: "Server") {
                SettingsRow(systemImage: model.data.systemImage, title: "Address", value: model.addressText)
                SettingsRow(systemImage: "person", title: "Account", value: model.accountText)
            }

            CredentialForm(
                account: CredentialSection(footer: model.passwordFooter, fields: [
                    CredentialField(title: "Password", placeholder: "Optional", text: $model.password, isSecure: true),
                ]),
                onSubmit: model.submit
            )

            if let errorMessage = model.errorMessage { SettingsFormError(errorMessage) }

            SettingsGroup {
                // One button that turns into Cancel, for the focus reason `SMBLoginView` gives.
                FormButton(title: model.primaryTitle, isWorking: model.isVerifying, action: model.primaryAction)
            }
        } header: {
            // iOS names the task in its bar.
            #if os(tvOS)
            FormIntroHeader(
                glyph: .symbol("key"),
                title: "Enter Password",
                subtitle: "Parallax couldn’t use the saved password for this server."
            )
            #endif
        }
        .navigationTitle("Enter Password")
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        // Full reset, not a bare cancel: a cancelled task's early returns skip the epilogue, which
        // would leave the spinner latched if the screen were re-entered.
        .onDisappear { model.cancel() }
    }
}
