import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// The iPhone Library tab's shell: renders `AppModel.libraries` — the same resolution the iPad
/// sidebar and tvOS focus root show, loaded by the root — and owns the load / empty / failure
/// states. `LibraryListView` below is pure presentation.
///
/// There is no separate file-server-only list: a file-server-only config is just a resolution with no Jellyfin
/// groups and no Favorites card, so one view covers both.
struct LibraryHostView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let libraries = app.libraries
        Group {
            switch libraries.screen {
            case .list(let unreachableNotice):
                LibraryListView(
                    groups: libraries.groups,
                    showsFavorites: libraries.hasJellyfinSource,
                    unreachableNotice: unreachableNotice
                )
                // No `.navigationSubtitle`: with several servers there is no one name to put
                // there. Server identity rides the per-server section headers inside the list.
            case .resolving:
                LibraryListLoadingPlaceholder()
            case .unreachable(let title, let message):
                StatusStateView.failure(title, message: message)
            case .empty(let title, let message):
                StatusStateView(title: title, systemImage: "rectangle.stack.badge.xmark", message: message)
            }
        }
        .navigationTitle(RootTabs.libraryTitle)
        .screenFloor()
    }
}
