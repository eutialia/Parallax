import SwiftUI
import ParallaxCore
import ParallaxJellyfin
import ParallaxFeatures

/// "Visible Libraries" picker (handoff 3h, the `4 of 6` row's destination). Lists a Jellyfin server's
/// libraries with a checkmark on each visible one; tapping toggles it. The de-selected set persists per
/// server (`ServerStore.setHiddenCollectionIDs`) and bumps the router's library revision, so the merged
/// library at every nav root (iPad sidebar, tvOS column, iPhone list) drops the hidden libraries live.
struct VisibleLibrariesView: View {
    let session: Session

    @State private var model: VisibleLibrariesModel

    init(session: Session, app: AppModel) {
        self.session = session
        _model = State(initialValue: VisibleLibrariesModel(session: session, app: app))
    }

    var body: some View {
        SettingsScaffold(showsBrand: false) {
            switch model.phase {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 140)
                    // A pushed tvOS screen with no focusable content traps the remote (Menu
                    // suspends the app instead of popping) — the loading and empty states here
                    // are exactly that, so each keeps a focus target. The error branch has its
                    // Retry button; the loaded branch has the library rows.
                    .tvFocusableSurface()
            case .failed(let message):
                SettingsRetryError(message: message) { Task { await model.load() } }
            case .empty:
                SettingsSectionFooter(VisibleLibrariesModel.emptyMessage)
                    .tvFocusableSurface()
            case .rows(let rows):
                SettingsGroup(footer: VisibleLibrariesModel.footer) {
                    ForEach(rows) { row in
                        Button { Task { await model.toggle(row.collection) } } label: {
                            SettingsRowLabel(
                                systemImage: row.symbolName,
                                iconSize: 20,
                                title: row.title,
                                accessory: row.isVisible ? .checkmark : .none
                            )
                        }
                        .tvListRowButton()
                        .accessibilityValue(row.accessibilityValue)
                    }
                }
            }
        }
        .navigationTitle(VisibleLibrariesModel.title)
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await model.load()
        }
    }
}

#if DEBUG
#Preview("Visible Libraries", traits: .fixedLayout(width: 540, height: 560)) {
    ScrollView {
        SettingsGroup(footer: "Hidden libraries won’t appear in your library list.") {
            Button {} label: { SettingsRowLabel(systemImage: "film", iconSize: 20, title: "Movies", accessory: .checkmark) }.buttonStyle(.plain)
            Button {} label: { SettingsRowLabel(systemImage: "tv", iconSize: 20, title: "TV Shows", accessory: .checkmark) }.buttonStyle(.plain)
            Button {} label: { SettingsRowLabel(systemImage: "music.note", iconSize: 20, title: "Music", accessory: .none) }.buttonStyle(.plain)
            Button {} label: { SettingsRowLabel(systemImage: "books.vertical", iconSize: 20, title: "Audiobooks", accessory: .checkmark) }.buttonStyle(.plain)
            Button {} label: { SettingsRowLabel(systemImage: "photo", iconSize: 20, title: "Home Videos", accessory: .none) }.buttonStyle(.plain)
        }
        .padding(Space.s18)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .screenFloor()
}
#endif
