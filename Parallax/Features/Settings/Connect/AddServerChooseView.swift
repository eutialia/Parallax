import SwiftUI
import ParallaxFeatures
import ParallaxJellyfin

/// Add-Server step 1 — choose the source type (handoff 3b). An intro lockup and one option row per
/// kind of server. Selecting an option pushes the matching sign-in step. The intro header (app icon + copy) shows on every platform — on
/// tvOS it's the screen's only identity, since the native collapsed-sidebar pill just reads "Settings".
struct AddServerChooseView: View {
    var onChooseJellyfin: () -> Void
    var onChooseSMB: () -> Void
    var onChooseWebDAV: () -> Void

    @State private var barTitle = BarTitleReveal()

    var body: some View {
        SettingsScaffold(showsBrand: false) {
            ServerTypeChoiceGroup(
                onChooseJellyfin: onChooseJellyfin, onChooseSMB: onChooseSMB, onChooseWebDAV: onChooseWebDAV)
        } header: {
            FormIntroHeader(title: "Add a Server", subtitle: "Choose how Parallax connects to your media.")
                .padding(.bottom, Space.s8)
                .barTitleHeader(barTitle)
        }
        .barTitle("Add Server", after: barTitle)
    }
}

/// The source-type option rows (Jellyfin Server / Network Share / WebDAV) — shared by the signed-in Add-Server choose step (`AddServerChooseView`) and the logged-out first-run
/// Connect flow (`ConnectSourceView`), which are the same choice in two entry points. One source of truth
/// for the copy + icons so the two surfaces can't drift.
struct ServerTypeChoiceGroup: View {
    var onChooseJellyfin: () -> Void
    var onChooseSMB: () -> Void
    var onChooseWebDAV: () -> Void

    var body: some View {
        SettingsGroup {
            SettingsListRow(
                image: "JellyfinGlyph",
                iconSize: IconSize.server,
                title: "Jellyfin Server",
                subtitle: "Sign in to your media server",
                accessory: .chevron,
                action: onChooseJellyfin
            )
            SettingsListRow(
                systemImage: "externaldrive.badge.wifi",
                iconSize: IconSize.server,
                title: "Network Share",
                subtitle: "Connect over SMB to a shared folder",
                accessory: .chevron,
                action: onChooseSMB
            )
            SettingsListRow(
                systemImage: FileServerData.webDAVSystemImage,
                iconSize: IconSize.server,
                title: "WebDAV",
                subtitle: "Connect to a folder on a web server",
                accessory: .chevron,
                action: onChooseWebDAV
            )
        }
    }
}

#if DEBUG
private struct AddServerChoosePreview: View {
    var body: some View {
        NavigationStack {
            AddServerChooseView(onChooseJellyfin: {}, onChooseSMB: {}, onChooseWebDAV: {})
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenFloor()
    }
}

#if os(tvOS)
#Preview("Add Server · choose", traits: .fixedLayout(width: 1920, height: 1080)) { AddServerChoosePreview() }
#else
#Preview("Add Server · choose", traits: .fixedLayout(width: 540, height: 760)) { AddServerChoosePreview() }
#endif
#endif
