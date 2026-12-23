import SwiftUI
import ParallaxCore
import ParallaxJellyfin
import ParallaxFeatures

/// "Visible Libraries" picker (handoff 3h, the `4 of 6` row's destination). Lists a Jellyfin server's
/// libraries, each with a switch. The de-selected set persists per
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
            if case .rows(let rows) = model.phase {
                SettingsGroup(footer: VisibleLibrariesModel.footer) {
                    ForEach(rows) { row in
                        SettingsToggle(systemImage: row.symbolName, title: row.title, isOn: row.isVisible) {
                            Task { await model.toggle(row.collection) }
                        }
                    }
                }
            }
        }
        .overlay {
            switch model.phase {
            case .rows:
                EmptyView()
            case .loading:
                ProgressView()
                    // A pushed tvOS screen with nothing to focus makes Menu close the app.
                    .tvFocusableSurface()
            case .failed(let message):
                StatusStateView(
                    title: VisibleLibrariesModel.failureTitle, systemImage: "exclamationmark.triangle",
                    message: message, action: .retry { Task { await model.load() } }
                )
            case .empty:
                StatusStateView(
                    title: VisibleLibrariesModel.emptyTitle, systemImage: "rectangle.stack",
                    message: VisibleLibrariesModel.emptyMessage
                )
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
