import SwiftUI
import ParallaxFeatures
import ParallaxJellyfin

/// Add-Server step 1 — choose the source type (handoff 3b). An intro lockup and one option row per
/// kind of server. Selecting an option pushes the matching sign-in step. The intro header (app icon + copy) shows on every platform — on
/// tvOS it's the screen's only identity, since the native collapsed-sidebar pill just reads "Settings".
struct AddServerChooseView: View {
    @State private var barTitle = BarTitleReveal()

    var body: some View {
        SettingsScaffold(showsBrand: false) {
            ServerTypeChoiceGroup()
        } header: {
            FormIntroHeader(title: "Add a Server", subtitle: "Choose how Parallax connects to your media.")
                .barTitleHeader(barTitle)
        }
        .barTitle("Add Server", after: barTitle)
    }
}

/// The kinds of server, offered by the Add Server step and by the signed-out Connect screen.
struct ServerTypeChoiceGroup: View {
    var body: some View {
        SettingsGroup {
            NavigationLink(value: AddServerRoute.jellyfin) {
                SettingsRow(image: "JellyfinGlyph", title: "Jellyfin Server", subtitle: "Sign in to your media server")
            }
            NavigationLink(value: AddServerRoute.smb) {
                SettingsRow(
                    systemImage: "externaldrive.badge.wifi", title: "Network Share",
                    subtitle: "Connect over SMB to a shared folder"
                )
            }
            NavigationLink(value: AddServerRoute.webDAV) {
                SettingsRow(
                    systemImage: FileServerData.webDAVSystemImage, title: "WebDAV",
                    subtitle: "Connect to a folder on a web server"
                )
            }
        }
    }
}

#if DEBUG
private struct AddServerChoosePreview: View {
    var body: some View {
        NavigationStack {
            AddServerChooseView()
        }
        .screenFloor()
    }
}

#if os(tvOS)
#Preview("Add Server · choose", traits: .fixedLayout(width: 1920, height: 1080)) { AddServerChoosePreview() }
#else
#Preview("Add Server · choose", traits: .fixedLayout(width: 540, height: 760)) { AddServerChoosePreview() }
#endif
#endif
