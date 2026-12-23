import ParallaxCore
import ParallaxFileBrowse

/// A sort menu: the fields it offers with their names, the direction pair for the field in force,
/// natural order first, said as what it means for that field ("Newest", "A to Z"), which of each is
/// picked, and whether the menu can be used yet. iPhone, iPad and Apple TV read the same words.
public nonisolated struct SortMenu<Field: Hashable & Sendable, Direction: Hashable & Sendable>: Equatable, Sendable {
    public struct FieldOption: Equatable, Sendable, Identifiable {
        public let value: Field
        public let title: String
        public var id: Field { value }
    }

    public struct DirectionOption: Equatable, Sendable, Identifiable {
        public let value: Direction
        public let title: String
        public let systemImage: String
        public var id: Direction { value }
    }

    public let fields: [FieldOption]
    public let directions: [DirectionOption]
    public let field: Field
    public let direction: Direction
    public let isEnabled: Bool

    /// The menu's own name, and what VoiceOver calls it.
    public static var title: String { "Sort" }
    public static var fieldPickerTitle: String { "Sort By" }
    public static var directionPickerTitle: String { "Order" }

    /// The name of the field in force.
    public var fieldTitle: String { fields.first { $0.value == field }?.title ?? "" }
}

public typealias LibrarySortMenu = SortMenu<ItemSort.Field, ItemSort.Direction>
public typealias BrowseSortMenu = SortMenu<BrowseSort.Field, BrowseSort.Direction>

public extension SortMenu where Field == ItemSort.Field, Direction == ItemSort.Direction {
    init(library sort: ItemSort, isEnabled: Bool = true) {
        fields = ItemSort.Field.allCases.map { FieldOption(value: $0, title: Self.title(of: $0)) }
        directions = Self.directions(for: sort.field)
        field = sort.field
        direction = sort.direction
        self.isEnabled = isEnabled
    }

    /// What a library's sort menu shows before its grid exists: the default order, not yet usable.
    static var placeholder: LibrarySortMenu { LibrarySortMenu(library: .defaultForLibrary, isEnabled: false) }

    private static func title(of field: ItemSort.Field) -> String {
        switch field {
        case .title: "Title"
        case .dateAdded: "Date Added"
        case .releaseDate: "Release Date"
        case .communityRating: "Rating"
        case .officialRating: "Parental Rating"
        }
    }

    private static func directions(for field: ItemSort.Field) -> [DirectionOption] {
        switch field {
        case .releaseDate, .dateAdded:
            [DirectionOption(value: .descending, title: "Newest", systemImage: "clock"),
             DirectionOption(value: .ascending, title: "Oldest", systemImage: "clock.arrow.circlepath")]
        case .title:
            [DirectionOption(value: .ascending, title: "A to Z", systemImage: "a.square"),
             DirectionOption(value: .descending, title: "Z to A", systemImage: "z.square")]
        case .communityRating:
            [DirectionOption(value: .descending, title: "Highest", systemImage: "star.fill"),
             DirectionOption(value: .ascending, title: "Lowest", systemImage: "star")]
        case .officialRating:
            [DirectionOption(value: .descending, title: "Highest", systemImage: "arrow.up"),
             DirectionOption(value: .ascending, title: "Lowest", systemImage: "arrow.down")]
        }
    }
}

public extension SortMenu where Field == BrowseSort.Field, Direction == BrowseSort.Direction {
    /// A file server records only a name and two timestamps, so its fields are its own.
    init(browse sort: BrowseSort, isEnabled: Bool = true) {
        fields = BrowseSort.Field.allCases.map { FieldOption(value: $0, title: Self.title(of: $0)) }
        directions = switch sort.field {
        case .name:
            [DirectionOption(value: .ascending, title: "A to Z", systemImage: "a.square"),
             DirectionOption(value: .descending, title: "Z to A", systemImage: "z.square")]
        case .dateModified, .dateCreated:
            [DirectionOption(value: .descending, title: "Newest", systemImage: "clock"),
             DirectionOption(value: .ascending, title: "Oldest", systemImage: "clock.arrow.circlepath")]
        }
        field = sort.field
        direction = sort.direction
        self.isEnabled = isEnabled
    }

    /// What a folder's sort menu shows before it is listed.
    static var placeholder: BrowseSortMenu { BrowseSortMenu(browse: .default, isEnabled: false) }

    private static func title(of field: BrowseSort.Field) -> String {
        switch field {
        case .name: "Name"
        case .dateModified: "Date Modified"
        case .dateCreated: "Date Created"
        }
    }
}
