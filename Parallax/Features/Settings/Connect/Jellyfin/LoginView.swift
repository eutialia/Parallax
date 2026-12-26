import SwiftUI
import ParallaxJellyfin
import ParallaxFeatures

/// The Jellyfin sign-in form, pushed from the signed-out Connect screen and from Settings.
struct LoginView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var vm: LoginViewModel

    /// - Parameters:
    ///   - prefilledServerURL: The address of a server Parallax already has, when signing in to it
    ///     again. Nil for a new one, where a server found on the network may fill the field.
    ///   - onSignedIn: Runs after a sign-in. Nil on the signed-out root, where the model moves the
    ///     router itself.
    init(app: AppModel, prefilledServerURL: String? = nil, onSignedIn: (() -> Void)?) {
        _vm = State(initialValue: LoginViewModel(app: app, prefilledServerURL: prefilledServerURL, onSignedIn: onSignedIn))
    }

    var body: some View {
        SettingsScaffold {
            switch vm.mode {
            case .password: passwordBody
            case .quickConnect: QuickConnectView(login: vm)
            }
        } header: {
            // iOS names the task in its bar.
            #if os(tvOS)
            FormIntroHeader(
                glyph: .templateImage("JellyfinGlyph"),
                title: "Sign In to Jellyfin",
                subtitle: "Enter your server address and account. Or use Quick Connect to approve from your phone, with no typing on the remote."
            )
            #endif
        }
        .task { await vm.discoverServers() }
        .onDisappear { vm.cancel() }
    }

    @ViewBuilder
    private var passwordBody: some View {
        if let group = vm.discoveredGroup {
            SettingsGroup(title: group.title) {
                ForEach(group.rows) { server in
                    Button { vm.pick(server) } label: {
                        SettingsRow(systemImage: "wifi", title: server.name, subtitle: server.address.absoluteString)
                    }
                }
            }
        }

        CredentialForm(
            server: CredentialSection(title: "Server", fields: [
                CredentialField(
                    title: "Address", placeholder: "https://jellyfin.example.com", text: $vm.serverURLInput,
                    keyboard: .URL, textContentType: .URL
                ),
            ]),
            account: CredentialSection(title: "Account", fields: [
                CredentialField(title: "Username", placeholder: "Required", text: $vm.username, textContentType: .username),
                CredentialField(
                    title: "Password", placeholder: "Optional", text: $vm.password,
                    isSecure: true, textContentType: .password
                ),
            ])
        ) { Task { await vm.submitIfReady() } }

        if let error = vm.errorMessage { SettingsFormError(error) }

        SettingsGroup(footer: quickConnectFooter) {
            // Needs a server and a username. Jellyfin accounts can have no password, so an empty one
            // does not hold the button back.
            FormButton(title: vm.primaryTitle, isWorking: vm.isWorking) { Task { await vm.primaryAction() } }
                .disabled(!vm.isPrimaryEnabled)
            FormButton(title: "Use Quick Connect", systemImage: "bolt.fill", strength: .quiet) {
                withAnimation(reduceMotion ? nil : .organicSettle) { vm.switchToQuickConnect() }
            }
            .disabled(!vm.canUseQuickConnect)
        }
    }

    /// Apple TV says this beside the list.
    private var quickConnectFooter: String? {
        #if os(tvOS)
        nil
        #else
        "Quick Connect signs you in with a code from your server, without a password."
        #endif
    }
}
