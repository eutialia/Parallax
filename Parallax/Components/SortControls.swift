import SwiftUI
import ParallaxCore
import ParallaxFileBrowse
import ParallaxFeatures

/// How a wall is sorted, and which genre it shows where its items have genres.
///
/// iPhone and iPad put it in the nav bar as one menu. Apple TV puts a row of chips above the tiles,
/// inside the scroll view: a toolbar item never takes focus there, and neither does a row pinned
/// outside the scroll once the wall has moved.
struct SortControls<Field: Hashable & Sendable, Direction: Hashable & Sendable>: View {
    private typealias Words = SortMenu<Field, Direction>

    /// One that can't be used yet holds the row's place on Apple TV, and greys out the button elsewhere.
    let menu: SortMenu<Field, Direction>
    /// Nil where nothing has a genre: a share's folder.
    let genres: GenreMenu?
    let onSelectField: (Field) -> Void
    let onSelectDirection: (Direction) -> Void
    let onSelectGenre: (String?) -> Void

    init(
        menu: SortMenu<Field, Direction>,
        genres: GenreMenu? = nil,
        onSelectField: @escaping (Field) -> Void,
        onSelectDirection: @escaping (Direction) -> Void,
        onSelectGenre: @escaping (String?) -> Void = { _ in }
    ) {
        self.menu = menu
        self.genres = genres
        self.onSelectField = onSelectField
        self.onSelectDirection = onSelectDirection
        self.onSelectGenre = onSelectGenre
    }

    /// The row's place above a wall that is still loading.
    init(placeholder menu: SortMenu<Field, Direction>, genres: GenreMenu? = nil) {
        self.init(menu: menu, genres: genres, onSelectField: { _ in }, onSelectDirection: { _ in })
    }

    #if os(tvOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // No `GlassEffectContainer`: on Apple TV it draws the chips' glass in a layer of its own,
        // which slips from them as focus lifts them.
        HStack(spacing: Space.s12) {
            if let genres, genres.slot != .none {
                chipOrStandIn(genreChip(genres), isReady: menu.isEnabled && genres.slot == .menu)
            }
            chipOrStandIn(sortChip, isReady: menu.isEnabled)
        }
        .disabled(!menu.isEnabled)
        .frame(maxWidth: .infinity)
        .padding(.top, AppLayout.chipRowTopPadding)
        .padding(.bottom, AppLayout.chipRowBottomClearance)
        // The chips sit over the middle columns alone; Up from any other column has to reach them.
        .tvFocusSection()
        .animation(reduceMotion ? nil : .contentSwap, value: genres?.slot)
    }

    /// Redaction would leave the glass on, and a shimmer over it draws it twice.
    @ViewBuilder
    private func chipOrStandIn(_ chip: some View, isReady: Bool) -> some View {
        if isReady {
            chip
        } else {
            chip.skeletonStandIn(in: Capsule())
        }
    }

    private var sortChip: some View {
        chip(Words.title, systemImage: "arrow.up.arrow.down") {
            // A control group's tiles don't draw in an Apple TV menu.
            Picker(Words.directionPickerTitle, selection: Binding(get: { menu.direction }, set: onSelectDirection)) {
                ForEach(menu.directions) { option in
                    Label(option.title, systemImage: option.systemImage).tag(option.value)
                }
            }
            .pickerStyle(.inline)
            fieldPicker
        }
    }

    private func genreChip(_ genres: GenreMenu) -> some View {
        chip(genres.title, systemImage: "theatermasks") {
            genrePicker(genres).pickerStyle(.inline)
        }
        .accessibilityLabel(GenreMenu.label)
        .accessibilityValue(genres.accessibilityValue)
    }

    /// Untinted: a tint colors the focused platter and leaves its label white.
    private func chip(_ title: String, systemImage: String, @ViewBuilder content: () -> some View) -> some View {
        Menu(title, systemImage: systemImage, content: content)
            .buttonStyle(.glass)
    }
    #else
    var body: some View {
        Menu {
            // In a menu, a control group is a row of tiles.
            ControlGroup {
                ForEach(menu.directions) { option in
                    Toggle(option.title, systemImage: option.systemImage, isOn: Binding(
                        get: { menu.direction == option.value }, set: { _ in onSelectDirection(option.value) }
                    ))
                }
            }
            fieldPicker.labelsHidden()
            if let genres, genres.isOffered {
                genrePicker(genres).pickerStyle(.menu)
            }
        } label: {
            if let genres {
                Label(GenreMenu.combinedTitle, systemImage: genres.isFiltering
                      ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
            } else {
                Label(Words.title, systemImage: "arrow.up.arrow.down")
            }
        }
        .disabled(!menu.isEnabled)
        .accessibilityValue(genres?.accessibilityValue ?? menu.fieldTitle)
    }
    #endif

    private var fieldPicker: some View {
        Picker(Words.fieldPickerTitle, selection: Binding(get: { menu.field }, set: onSelectField)) {
            ForEach(menu.fields) { Text($0.title).tag($0.value) }
        }
        .pickerStyle(.inline)
    }

    private func genrePicker(_ genres: GenreMenu) -> some View {
        Picker(selection: Binding(get: { genres.selected }, set: onSelectGenre)) {
            Text(GenreMenu.clearTitle).tag(String?.none)
            ForEach(genres.genres, id: \.self) { Text($0).tag(Optional($0)) }
        } label: {
            Label(genres.title, systemImage: "theatermasks")
        }
    }
}

#if DEBUG
private struct SortControlsCatalog: View {
    @State private var sort = ItemSort.defaultForLibrary
    @State private var genre: String? = "Drama"

    var body: some View {
        VStack(spacing: Space.s30) {
            library(GenreMenu(genres: ["Crime", "Drama"], selected: nil))
            library(GenreMenu(genres: ["Crime", "Drama"], selected: genre))
            library(GenreMenu(genres: [], selected: nil))
            library(GenreMenu(genres: [], selected: nil, isLoading: true))
            SortControls(menu: BrowseSortMenu(browse: .default), onSelectField: { _ in }, onSelectDirection: { _ in })
            SortControls(placeholder: LibrarySortMenu.placeholder, genres: .placeholder)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenFloor()
    }

    private func library(_ genres: GenreMenu) -> some View {
        SortControls(
            menu: LibrarySortMenu(library: sort),
            genres: genres,
            onSelectField: { sort = ItemSort(field: $0, direction: sort.direction) },
            onSelectDirection: { sort = ItemSort(field: sort.field, direction: $0) },
            onSelectGenre: { genre = $0 }
        )
    }
}

/// Library, one filtered to a genre, one with no genres, one whose genres are loading, a share's
/// folder, and a loading wall's place for the row.
#Preview("Sort controls · light") {
    SortControlsCatalog().preferredColorScheme(.light)
}

#Preview("Sort controls · dark") {
    SortControlsCatalog().preferredColorScheme(.dark)
}
#endif
