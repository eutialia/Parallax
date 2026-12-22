import ParallaxCore
import ParallaxJellyfin

/// The Jellyfin server a player streams from: the negotiation and the reports that go to it, and
/// the library it reads the item, its segments, its neighbours and its artwork from.
struct JellyfinPlayback: Sendable {
    let info: PlaybackInfoService
    let library: LibraryRepository
    let images: ImagePipelineFactory
    let linkQuality: ServerLinkQuality
    let session: Session
}
