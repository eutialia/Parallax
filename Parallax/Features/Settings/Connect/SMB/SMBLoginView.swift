import SwiftUI
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxFeatures

/// Add-SMB-server form: collects host + credentials, validates the connection by
/// enumerating shares, then hands off to `LibraryPickerView` to let the user
/// choose which shares to mount as libraries.
///
/// Discovery lifecycle mirrors `LoginView`: `SMBAddServerModel.discoverServers()` runs for as
/// long as the form is up.
struct SMBLoginView: View {
    /// Called after a server is successfully saved (shares selected + stored in Keychain).
    var onAdded: () -> Void

    /// The add-server flow, shared with the pushed share picker.
    @State private var model: SMBAddServerModel

    init(app: AppModel, onAdded: @escaping () -> Void) {
        _model = State(initialValue: app.makeSMBAddServer())
        self.onAdded = onAdded
    }

    var body: some View {
        @Bindable var model = model
        SettingsScaffold {
            if let group = model.discoveredGroup {
                SettingsGroup(title: group.title, footer: group.footer) {
                    ForEach(group.rows) { server in
                        Button { model.pick(server) } label: {
                            SettingsRow(systemImage: "network", title: server.name, subtitle: server.host)
                        }
                    }
                }
            }

            CredentialForm(
                server: CredentialSection(title: "Server", fields: [
                    // The placeholder has to read as an example: a hostname that looked real was
                    // taken for a server found on the network.
                    CredentialField(title: "Address", placeholder: "e.g. 192.168.1.10", text: $model.host, keyboard: .URL),
                ]),
                account: CredentialSection(title: "Sign In", footer: "Leave blank to connect as a guest.", fields: [
                    CredentialField(title: "Username", placeholder: "Optional", text: $model.username),
                    CredentialField(title: "Password", placeholder: "Optional", text: $model.password, isSecure: true),
                ]),
                onSubmit: model.submitIfReady
            )

            if let error = model.connectionError { SettingsFormError(error) }

            SettingsGroup {
                // One button that turns into Cancel, never a disabled Connect beside a new Cancel:
                // on Apple TV, disabling the focused control leaves focus nowhere to go and the
                // remote goes dead.
                FormButton(title: model.primaryTitle, isWorking: model.isConnecting, action: model.primaryAction)
                    .disabled(!model.isPrimaryEnabled)
            }
        } header: {
            // iOS names the task in its bar.
            #if os(tvOS)
            FormIntroHeader(
                glyph: .symbol("externaldrive.badge.wifi"),
                title: "Network Share",
                subtitle: "Connect over SMB to a shared folder."
            )
            #endif
        }
        .task { await model.discoverServers() }
        // Tear down any in-flight connection test when leaving the form (Menu/Back, or a tab
        // switch away) — a full reset, not just task cancellation: a cancelled task's early
        // returns skip the epilogue, and a bare cancel left `isConnecting` latched, so switching
        // tabs mid-connect and back showed a stale Cancel+spinner with no live task behind it.
        .onDisappear { model.cancelConnect() }
        .navigationDestination(isPresented: $model.showShareSelector) {
            LibraryPickerView(
                noun: "Shares", systemImage: "externaldrive.badge.wifi", rows: model.shareRows,
                onToggle: model.toggleShare, saveError: model.saveError, addTitle: model.addButtonTitle,
                isSaving: model.isSaving, canSave: model.canSave,
                onSave: { Task { if await model.save() { onAdded() } } }
            )
            .tvHidesTabSidebar()
        }
    }
}
