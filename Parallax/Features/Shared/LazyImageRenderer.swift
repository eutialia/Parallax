import SwiftUI
import Nuke
import ParallaxJellyfin
import ParallaxFeatures

/// Loads a raw image URL through the per-`Session` Nuke pipeline. Split out as its own
/// view so the pipeline lookup happens inside a body with a stable identity, avoiding
/// repeated actor hops on every outer parent redraw. Used by `MediaImage` for item art
/// that needs the session-scoped pipeline — this is the one place that resolves it.
struct LazyImageRenderer: View {
    let url: URL
    let session: Session
    var contentMode: ContentMode = .fill
    /// Pipeline-level processors (e.g. the logo alpha-trim). Part of Nuke's cache key via each
    /// processor's `identifier`, so processed variants cache independently of the original.
    var processors: [any ImageProcessing] = []

    @Environment(AppModel.self) private var app
    @State private var loadedSession: Session?

    var body: some View {
        // Read `loadedSession` so cold-cache tiles re-render once their `.task` populates the
        // factory's lock cache. Warm-cache renders (every tile after the first) hit
        // `cachedPipeline(for:)` synchronously on Frame 0 and never attach a `.task` or hop actors.
        let _ = loadedSession
        Group {
            if let activePipeline = app.services.imagePipelineFactory.cachedPipeline(for: session) {
                LazyImage(request: ImageRequest(url: url, processors: processors)) { state in
                    if let image = state.image {
                        image.resizable().aspectRatio(contentMode: contentMode)
                            .accessibilityIgnoresInvertColors()
                            .artworkFadeIn(isMemoryHit: state.isArtworkMemoryHit)
                    }
                }
                .pipeline(activePipeline)
            } else {
                // Key on the whole session, not just session.id: when the user signs
                // out and back into the SAME server the ServerID is unchanged but the
                // access token rotates. `cachedPipeline(for:)` returns nil for the new
                // token, switching back to this branch (cancelling in-flight tasks on
                // the stale pipeline) until the rebuilt pipeline is cached.
                Color.clear
                    .task(id: session) {
                        _ = await app.services.imagePipelineFactory.pipeline(for: session)
                        loadedSession = session
                    }
            }
        }
    }
}
