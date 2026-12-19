import Foundation
import ParallaxCore

/// What a media tile reads: its title, the caption and progress bar on its art, and the title row
/// under it with its two-ended detail line. A tile carries text on its art or under it, never
/// both; a progress bar is not text and may sit on the art of either.
public nonisolated struct TileText: Equatable, Sendable {
    /// The band over the bottom of the art. At least one of the two is there.
    public struct Footer: Equatable, Sendable {
        public let caption: String?
        /// 0 to 1, above 0.
        public let progress: Double?
    }

    /// The second line under the art. At least one end is there.
    public struct Line: Equatable, Sendable {
        public let leading: String?
        /// Short fixed facts, a duration or "22 min left": the leading end gives way first.
        public let trailing: String?
    }

    public let title: String
    /// Whether the title is drawn under the art. A poster carries its title in its art.
    public let showsTitleUnderArt: Bool
    public let line: Line?
    public let footer: Footer?
    /// The title is a file's name. A release name opens with its show, so one line ends before
    /// the episode number: the title takes two.
    public private(set) var titleIsFileName = false

    /// The title, then the line under the art: VoiceOver reads the tile as one element.
    public var accessibilityLabel: String {
        [title, line?.leading, line?.trailing].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// What a card of the item now playing opens its line with.
    static let playingWord = "Playing"

    /// The card of what is playing: its line opens with "Playing".
    func playing() -> TileText {
        TileText(
            title: title, showsTitleUnderArt: showsTitleUnderArt,
            line: Line(leading: Self.playingLine(line?.leading), trailing: line?.trailing), footer: footer,
            titleIsFileName: titleIsFileName)
    }

    static func playingLine(_ line: String?) -> String {
        [playingWord, line].compactMap(\.self).joined(separator: " · ")
    }

    /// A poster: the art alone, its title only for VoiceOver.
    public static func poster(_ title: String) -> TileText {
        TileText(title: title, showsTitleUnderArt: false, line: nil, footer: Self.footer(caption: nil, progress: nil))
    }

    /// A caption and a progress bar on the art, and nothing under it.
    public static func onArt(_ title: String, caption: String?, progress: Double?) -> TileText {
        TileText(title: title, showsTitleUnderArt: false, line: nil, footer: Self.footer(caption: caption, progress: progress))
    }

    /// The title and a detail line under the art, with at most a progress bar on it.
    public static func underArt(_ title: String, leading: String?, trailing: String?, progress: Double? = nil) -> TileText {
        let (leading, trailing) = (leading.flatMap(Self.nonEmpty), trailing.flatMap(Self.nonEmpty))
        return TileText(
            title: title, showsTitleUnderArt: true,
            line: leading == nil && trailing == nil ? nil : Line(leading: leading, trailing: trailing),
            footer: Self.footer(caption: nil, progress: progress)
        )
    }

    /// A file-server film: its size from the listing, and its length once its thumbnail has read it,
    /// or the minutes left and the bar while it is partway.
    static func file(_ item: Item, duration: Duration?, minutesLeft: Int?, progress: Double?) -> TileText {
        let size: String? = if case .movie(let movie) = item, let bytes = movie.size {
            bytes.formatted(.byteCount(style: .file))
        } else {
            nil
        }
        let time = minutesLeft.flatMap { $0 > 0 ? "\($0) min left" : nil } ?? duration?.compactRuntimeLabel
        var text = underArt(item.displayTitle, leading: size, trailing: time, progress: progress)
        text.titleIsFileName = true
        return text
    }

    private static func footer(caption: String?, progress: Double?) -> Footer? {
        let caption = caption.flatMap(nonEmpty)
        let progress = progress.flatMap { $0 > 0 ? $0 : nil }
        return caption == nil && progress == nil ? nil : Footer(caption: caption, progress: progress)
    }

    private static func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }
}
