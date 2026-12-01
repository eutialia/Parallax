import ParallaxCore

/// What a Home shelf poster carries on its image: the caption and the progress bar. Continue
/// Watching shows time left and how far in; Next Up shows the episode and its length.
public nonisolated struct HomeShelfTile: Equatable, Sendable {
    public enum Shelf: Sendable { case continueWatching, nextUp }

    public let caption: String?
    public let progress: Double?
    private let title: String

    /// What the poster reads: the caption and the bar on its art, nothing under it.
    public var text: TileText { .onArt(title, caption: caption, progress: progress) }

    public init(item: Item, on shelf: Shelf) {
        title = item.displayTitle
        switch (item, shelf) {
        case (.episode(let episode), .continueWatching):
            caption = episode.shelfFooterCaption(showRuntimeLength: false)
            progress = episode.shelfPlaybackProgress
        case (.episode(let episode), .nextUp):
            caption = episode.shelfFooterCaption(showTimeRemaining: false)
            progress = nil
        case (.movie, .continueWatching):
            caption = Self.timeLeft(item)
            progress = item.userData.playedFraction(runtimeTicks: item.runtime.map { Int64($0.components.seconds) * 10_000_000 })
        case (.series, .continueWatching):
            caption = Self.timeLeft(item)
            progress = nil
        case (.movie, .nextUp), (.series, .nextUp):
            caption = nil
            progress = nil
        }
    }

    private static func timeLeft(_ item: Item) -> String? {
        item.userData.remainingMinutes(runtime: item.runtime).map { "\($0) min left" }
    }
}

/// A progress shelf under the Home hero: its title and what is on it.
public nonisolated struct HomeShelfSection: Identifiable, Sendable {
    public let shelf: HomeShelfTile.Shelf
    public let title: String
    public let items: [SourcedItem]
    public var id: HomeShelfTile.Shelf { shelf }
}
