import SwiftUI
import ParallaxFeatures

/// The Settings "Storage" section: one row that clears the thumbnails made for file servers, with
/// the room they take beside it.
struct ThumbnailCacheCard: View {
    @State private var model: ThumbnailCacheModel
    @State private var isConfirming = false

    init(app: AppModel) {
        _model = State(initialValue: app.makeThumbnailCache())
    }

    var body: some View {
        SettingsGroup(
            title: "Storage",
            footer: "Cached artwork and thumbnails. Clearing won’t remove anything from your sources."
        ) {
            SettingsButton(
                systemImage: "photo.on.rectangle", title: "Clear Thumbnail Cache", value: model.sizeLabel,
                role: .destructive
            ) {
                if model.canClear { isConfirming = true }
            }
            // Apple TV keeps it enabled when there is nothing to clear: confirming the clear hands
            // focus back to this row.
            #if !os(tvOS)
            .disabled(!model.canClear)
            #endif
            // On the row, not the section: a list runs a section's modifiers once for each part of it.
            .task { await model.measure() }
            .confirmationDialog("Clear thumbnail cache?", isPresented: $isConfirming, titleVisibility: .visible) {
                Button("Clear Cache", role: .destructive) { Task { await model.clear() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(model.clearMessage)
            }
        }
    }
}
