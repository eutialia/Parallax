import ParallaxCore

public extension CollectionType {
    /// The library's glyph on its card chip, its sidebar row and its Visible Libraries row. Outline
    /// variants, per Apple's sidebar convention: the system fills the selected row itself. Jellyfin
    /// gives no icon, so the glyph follows the media domain, and anything unrecognised takes the
    /// generic library glyph. A mixed library holds films and shows, so neither glyph is honest there.
    nonisolated var symbolName: String {
        switch self {
        case .movies: "film"
        case .tvShows: "tv"
        case .mixed: "rectangle.stack"
        case .other(let raw):
            switch raw.lowercased() {
            case let kind where kind.contains("music"): "music.note"
            case let kind where kind.contains("book"): "books.vertical"
            case let kind where kind.contains("photo") || kind.contains("home"): "photo"
            default: "rectangle.stack"
            }
        }
    }
}

public extension LibraryEntry {
    /// The glyph on this library's sidebar tab: the server kind's for a file-server share, the media
    /// type's for a Jellyfin collection.
    nonisolated var tabSymbolName: String {
        switch source {
        case .fileServer(let ref): ref.data.systemImage
        case .jellyfin: collection.collectionType.symbolName
        }
    }
}

/// What a library card in the Library list reads: its chip glyph, the name drawn on it, and the name
/// VoiceOver reads.
public nonisolated struct LibraryCardText: Equatable, Sendable {
    public let chipSymbol: String
    /// The name set in text on a self-painted card. nil on a Jellyfin banner, whose art carries it.
    public let drawnName: String?
    public let accessibilityLabel: String

    public init(_ entry: LibraryEntry) {
        chipSymbol = entry.collection.collectionType.symbolName
        accessibilityLabel = entry.collection.name
        drawnName = switch entry.source {
        case .jellyfin: nil
        case .fileServer: entry.collection.name
        }
    }

    private init(chipSymbol: String, drawnName: String?, accessibilityLabel: String) {
        self.chipSymbol = chipSymbol
        self.drawnName = drawnName
        self.accessibilityLabel = accessibilityLabel
    }

    /// The cross-server Favorites card, which has no server art and so writes its name.
    public static let favorites = LibraryCardText(chipSymbol: "heart", drawnName: "Favorites", accessibilityLabel: "Favorites")
}
