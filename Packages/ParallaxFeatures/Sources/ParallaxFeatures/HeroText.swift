import Foundation
import ParallaxCore

/// What a hero band reads: the eyebrow over it, its title, and the line under the title.
public nonisolated struct HeroText: Equatable, Sendable {
    public enum Subtitle: Equatable, Sendable {
        /// The item's overview, run into one paragraph for the hero's line cap.
        case overview(String)
        /// The year and runtime, for an item with no overview.
        case metadata(String)
    }

    public let eyebrow: String?
    /// The text title, and the logo's VoiceOver label when a logo stands in for it.
    public let title: String
    /// The server's transparent logo, drawn in place of the text title. Only over landscape art: a
    /// portrait poster often has the logo baked in already.
    public let logo: ImageRef?
    public let subtitle: Subtitle?

    public init(item: Item, eyebrow: String? = nil, regularWidth: Bool) {
        self.eyebrow = eyebrow
        title = item.displayTitle
        logo = item.heroArtwork(regularWidth: regularWidth).kind == .primary ? nil : item.heroLogoRef
        subtitle = if let overview = item.overview.map(OverviewFormatting.heroBlurb), !overview.isEmpty {
            .overview(overview)
        } else {
            item.heroMetadataLine.map(Subtitle.metadata)
        }
    }

    public init(entry: HomeHeroFeedEntry, regularWidth: Bool) {
        self.init(item: entry.presentation, eyebrow: entry.eyebrow.rawValue, regularWidth: regularWidth)
    }
}

public nonisolated enum OverviewFormatting {
    /// Jellyfin separates paragraphs with a single newline; blank lines and a leading ideographic
    /// space are dropped (`whitespacesAndNewlines` holds U+3000).
    private static let trimCharacters = CharacterSet.whitespacesAndNewlines

    public static func paragraphs(from text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: trimCharacters) }
            .filter { !$0.isEmpty }
    }

    /// One flowing paragraph: a line limit counts every rendered line, so newlines would spend the
    /// hero's few lines on breaks.
    public static func heroBlurb(from text: String) -> String {
        paragraphs(from: text).joined(separator: " ")
    }
}

public extension Item {
    /// Hero band art: landscape 16:9 on a regular-width band, the 2:3 primary poster otherwise.
    nonisolated func heroArtwork(regularWidth: Bool) -> (ref: ImageRef?, kind: ImageKind) {
        if regularWidth { return landscapeArtwork }
        return switch self {
        case .movie(let m): (m.imageRef(.primary), .primary)
        case .series(let s): (s.imageRef(.primary), .primary)
        case .episode(let e): (e.imageRef(.primary), .primary)
        }
    }

    /// The transparent logo for a hero title. Movies and series only.
    nonisolated var heroLogoRef: ImageRef? {
        switch self {
        case .movie(let m): m.imageRef(.logo)
        case .series(let s): s.imageRef(.logo)
        case .episode: nil
        }
    }

    /// 16:9 art for Home's rows and the hero, so a row tile and the hero sample the same picture and
    /// the zoom between them stays seamless: the thumb, then a backdrop, then the primary. An
    /// episode's primary is already a 16:9 still. The ref and its kind travel together because the
    /// image cache keys on both.
    nonisolated var landscapeArtwork: (ref: ImageRef?, kind: ImageKind) {
        func pick(_ thumb: ImageRef?, _ backdrop: ImageRef?, _ primary: ImageRef?) -> (ref: ImageRef?, kind: ImageKind) {
            if let thumb { return (thumb, .thumb) }
            if let backdrop { return (backdrop, .backdrop(index: 0)) }
            return (primary, .primary)
        }
        return switch self {
        case .movie(let m): pick(m.imageRef(.thumb), m.imageRef(.backdrop(index: 0)), m.imageRef(.primary))
        case .series(let s): pick(s.imageRef(.thumb), s.imageRef(.backdrop(index: 0)), s.imageRef(.primary))
        case .episode(let e): (e.imageRef(.primary), .primary)
        }
    }

    /// A library or Favorites grid tile's words: its poster carries the title, and an item with no
    /// poster writes it on the blank tile.
    nonisolated var gridText: TileText {
        gridImageRef == nil ? .onArt(displayTitle, caption: displayTitle, progress: nil) : .poster(displayTitle)
    }

    /// A library or Favorites grid tile's 2:3 art: each item's own primary picture.
    nonisolated var gridImageRef: ImageRef? {
        switch self {
        case .movie(let m): m.imageRef(.primary)
        case .series(let s): s.imageRef(.primary)
        case .episode(let e): e.imageRef(.primary)
        }
    }

    /// Poster-ratio (2:3) shelf art. An episode takes its season's poster, then its series', then
    /// its own still.
    nonisolated var homeShelfImageRef: ImageRef? {
        switch self {
        case .movie(let m): m.imageRef(.primary)
        case .series(let s): s.imageRef(.primary)
        case .episode(let e): e.seasonImageRef ?? e.seriesImageRef ?? e.imageRef(.primary)
        }
    }
}
