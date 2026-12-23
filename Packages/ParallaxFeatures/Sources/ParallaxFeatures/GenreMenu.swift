/// The genre filter's menu: the genres it offers, the one picked, and what its label and
/// VoiceOver say. iPhone and iPad nest it in the nav-bar Sort menu; Apple TV shows it as a chip.
public nonisolated struct GenreMenu: Equatable, Sendable {
    public static let clearTitle = "All Genres"
    /// The chip's name for VoiceOver, and its picker's title.
    public static let label = "Genre"
    /// The iPhone and iPad menu that carries sort and genre together.
    public static let combinedTitle = "Sort and Genre"

    /// Where Apple TV's genre chip sits: held open while the genres load, the menu once some came
    /// back, and nothing when there are none, so Sort centers alone.
    public enum Slot: Equatable, Sendable { case loading, menu, none }

    public let genres: [String]
    public let selected: String?
    public let isLoading: Bool

    public init(genres: [String], selected: String?, isLoading: Bool = false) {
        self.genres = genres
        self.selected = selected
        self.isLoading = isLoading
    }

    /// Before there is a wall to filter.
    public static let placeholder = GenreMenu(genres: [], selected: nil, isLoading: true)

    public var title: String { selected ?? "Genre" }
    public var accessibilityValue: String { selected ?? Self.clearTitle }
    /// Whether the iPhone and iPad sort menu nests the genre picker: only once there are genres.
    public var isOffered: Bool { !genres.isEmpty }
    /// A genre is narrowing the grid.
    public var isFiltering: Bool { selected != nil }
    public var slot: Slot { isLoading ? .loading : genres.isEmpty ? .none : .menu }
}
