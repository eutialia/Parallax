import SwiftUI
import os
import ParallaxCore
import ParallaxJellyfin
import ParallaxFeatures

/// The logged-out entry point, folded onto the same surface as Settings: a `SettingsScaffold`
/// hosting a CONNECT group with the two source choices. Tapping a choice PUSHES its add flow
/// (Jellyfin sign-in / SMB connect) on this screen's own `NavigationStack` — the same push model
/// Settings uses for "Add Server", so logged-out and signed-in read identically. There's no in-place
/// slide any more, so the old chromeless/cover/persisted-VM machinery is gone.
///
/// A successful Jellyfin sign-in (`LoginView` with `onSignedIn` nil drives the router itself) or a first
/// SMB add routes to home, which unmounts this whole view.
struct ConnectSourceView: View {
    let app: AppModel
    @State private var path: [AddServerRoute] = []
    @State private var settings: SettingsViewModel

    init(app: AppModel) {
        self.app = app
        _settings = State(initialValue: SettingsViewModel(app: app))
    }

    var body: some View {
        NavigationStack(path: $path) {
            SettingsScaffold {
                // Above the "add something" choices, because this isn't adding anything: it's the
                // server you already had, one tap from working again. Landing here after a token
                // was revoked and being offered only a blank "Jellyfin Server" form would mean
                // retyping an address the app still has on disk.
                if let group = settings.signedOutGroup {
                    SettingsGroup(title: group.title, footer: group.footer) {
                        ForEach(group.rows) { server in
                            SignedOutServerButton(
                                server: server,
                                onSignIn: { path.append(.signInAgain($0.signInAddress)) },
                                onRemove: { id in Task { await settings.removeSignedOutServer(id) } }
                            )
                        }
                    }
                }
                ServerTypeChoiceGroup()
            } header: {
                FormIntroHeader(title: "Parallax", subtitle: settings.connectSubtitle)
            }
            // Signing in or saving a first server routes home, which unmounts this view.
            .addServerDestinations(app: app, onSignedIn: nil, onAdded: {})
        }
        .task { await settings.refresh() }
        // The surface color is owned by whoever wraps this per platform — `tvSettingsFloor()` on
        // tvOS, the hosted `SettingsScaffold` on iOS — so this view paints none of its own.
        .tvSettingsFloor()
    }
}

/// The logged-out root. Hosts `ConnectSourceView` full-screen on every platform — there's no signed-in
/// state behind it to peek at, so no sheet idiom; the scaffold gives the same flat settings look
/// whether you're signed in or out.
struct LoggedOutRootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ConnectSourceView(app: app)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if DEBUG
/// Env-free renders of the logged-out Connect surface — the real `ConnectSourceView` reads
/// `AppModel`/`AppRouter`, so it can't render in a preview. Mirrors the body's scaffold +
/// groups.
private struct ConnectPreview: View {
    var signedOut: [SignedOutServerRow] = []

    var body: some View {
        SettingsScaffold {
            if !signedOut.isEmpty {
                SettingsGroup(
                    title: "Signed Out",
                    footer: "Parallax still has these servers, but not a valid sign-in for them."
                ) {
                    ForEach(signedOut) { server in
                        SignedOutServerButton(server: server, onSignIn: { _ in }, onRemove: { _ in })
                    }
                }
            }
            ServerTypeChoiceGroup()
        } header: {
            FormIntroHeader(
                title: "Parallax",
                subtitle: signedOut.isEmpty ? "Choose how to connect" : "Sign back in, or add another source"
            )
        }
        .screenFloor()
    }

    static func row(_ name: String, _ host: String) -> SignedOutServerRow? {
        SignedOutServerRow(PersistedServer(
            id: ServerID(rawValue: host),
            kind: .jellyfin(JellyfinServerData(
                serverURL: URL(string: "https://\(host):8096")!,
                serverName: name,
                user: UserSnapshot(id: "u", name: "alice", serverLastUpdatedAt: nil)
            ))
        ))
    }
}

#Preview("Connect · logged out", traits: .fixedLayout(width: 1920, height: 1080)) {
    ConnectPreview().preferredColorScheme(.dark)
}

/// The state a revoked token lands you in when it was your ONLY source: the server you already had
/// is offered first, one tap from working again, instead of a blank form that makes you retype an
/// address the app still has on disk.
#Preview("Connect · signed out server", traits: .fixedLayout(width: 540, height: 980)) {
    ConnectPreview(signedOut: [ConnectPreview.row("home-jellyfin", "jellyfin.example.lan")].compactMap { $0 })
}
#endif
