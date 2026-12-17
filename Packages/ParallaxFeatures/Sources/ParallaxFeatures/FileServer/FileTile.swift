import Foundation
import ParallaxCore

/// What a file-server film's tile shows: its picture, the words under it, the bar on it while
/// the film is partway, and the check once it is finished.
public nonisolated struct FileTile: Equatable, Sendable {
    public let text: TileText
    public let artwork: ArtworkSource
    /// The check only: the bar on the art carries partial progress, as on the season rows.
    public let badge: WatchedBadge

    /// The tile as the listing alone describes it, before its picture and progress are read.
    public init(listed item: Item) {
        self.init(item: item, artwork: .none, resumeFrame: nil, progress: nil)
    }

    /// A tile with no picture, `length` long and watched as far as `progress`, for previews.
    public static func preview(_ item: Item, length: Duration, progress: FileProgress) -> FileTile {
        FileTile(
            item: item, artwork: MediaArtwork(source: .none, duration: length), resumeFrame: nil, progress: progress)
    }

    /// - Parameters:
    ///   - artwork: the file's own thumbnail, and the length it read.
    ///   - resumeFrame: the picture kept where the film was stopped, if any.
    init(item: Item, artwork: MediaArtwork, resumeFrame: ArtworkSource?, progress: FileProgress?) {
        let length = Self.length(of: progress, thumbnail: artwork.duration)
        let position = progress?.resumePosition
        self.artwork = resumeFrame ?? artwork.source
        self.badge = progress == .finished ? .watched : .none
        self.text = .file(
            item, duration: artwork.duration,
            minutesLeft: position.flatMap { position in length.map { Self.minutesLeft(position, of: $0) } },
            progress: position.flatMap { position in length.map { position / $0 } })
    }

    private init(text: TileText, artwork: ArtworkSource, badge: WatchedBadge) {
        (self.text, self.artwork, self.badge) = (text, artwork, badge)
    }

    /// The card of the film now playing: its line opens with "Playing".
    func playing() -> FileTile {
        FileTile(text: text.playing(), artwork: artwork, badge: badge)
    }

    /// The film's length: what was saved with its position, or for a position saved before
    /// lengths were, what its thumbnail read.
    private static func length(of progress: FileProgress?, thumbnail: Duration?) -> Double? {
        guard case .partway(_, let saved) = progress else { return nil }
        return (saved ?? thumbnail?.fractionalSeconds).flatMap { $0 > 0 ? $0 : nil }
    }

    /// Whole minutes left as the episode and Home captions count them: whole seconds of each,
    /// then the minutes rounded up.
    static func minutesLeft(_ position: Double, of length: Double) -> Int {
        (max(0, Int(length) - Int(position)) + 59) / 60
    }
}
