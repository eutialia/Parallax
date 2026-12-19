#if !os(tvOS)
import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// The library's nav-bar sort+genre menu: the direction pair as a Photos-style tile row, the sort
/// fields, and Genre as a nested submenu. A plain SwiftUI `Menu` with a `Label` so the system can
/// lay it out like any toolbar item: on the iPhone Duo it joins the side toolbar with Back, and in
/// an overflow menu it shows its title. Mounting needs no view model (it renders from plain
/// values), which keeps the toolbar item from only appearing after the push animation settled.
struct LibrarySortMenuButton: View {
    /// The fields and directions, and whether the menu is usable yet: a library's grid mounts it
    /// before its view model exists, from `LibrarySortMenu.placeholder`.
    let sortMenu: LibrarySortMenu
    let genreMenu: GenreMenu
    let onSelectField: (ItemSort.Field) -> Void
    let onSelectDirection: (ItemSort.Direction) -> Void
    let onSelectGenre: (String?) -> Void

    var body: some View {
        Menu {
            SortMenuSections(menu: sortMenu, onSelectField: onSelectField, onSelectDirection: onSelectDirection)
            if genreMenu.isOffered {
                Picker(selection: Binding(get: { genreMenu.selected }, set: onSelectGenre)) {
                    Text(GenreMenu.clearTitle).tag(String?.none)
                    ForEach(genreMenu.genres, id: \.self) { Text($0).tag(Optional($0)) }
                } label: {
                    Label(genreMenu.title, systemImage: "theatermasks")
                }
                .pickerStyle(.menu)
            }
        } label: {
            // Resting: the bare funnel. A genre filter flips it to the filled-disc variant: the
            // stock active-filter signal, and the only in-palette state change a monochrome bar has.
            Label(GenreMenu.combinedTitle, systemImage: genreMenu.isFiltering
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .disabled(!sortMenu.isEnabled)
        .accessibilityValue(genreMenu.accessibilityValue)
    }
}

#if DEBUG
/// Bar-symmetry ruler for the library screen, in real pushed-state chrome: a
/// system BACK button leading, the sort menu trailing, red rules at
/// the grid's content margin on BOTH edges, and a poster stand-in flush to
/// each rule. What it proves (run `scripts/render-ruler.py --pt-width 398
/// --scan-row auto --scan-from 0` after rendering DARK): both platters park at
/// the system 16pt, mirror-symmetric, each flush with its tile edge. The open
/// menu itself only exists at runtime.
#Preview("Library bar alignment", traits: .fixedLayout(width: 393, height: 740)) {
    NavigationStack(path: .constant(NavigationPath(["grid"]))) {
        Color.background
            .navigationDestination(for: String.self) { _ in
                ScrollView {
                    HStack {
                        RoundedRectangle(cornerRadius: Radius.tile)
                            .fill(.blue.opacity(0.5))
                            .frame(width: 110, height: 160)
                        Spacer()
                        RoundedRectangle(cornerRadius: Radius.tile)
                            .fill(.blue.opacity(0.5))
                            .frame(width: 110, height: 160)
                    }
                }
                .contentMargins(.horizontal, AppLayout.contentHMargin(idiom: .compact), for: .scrollContent)
                .previewRuler(
                    leading: AppLayout.contentHMargin(idiom: .compact),
                    trailing: AppLayout.contentHMargin(idiom: .compact)
                )
                .navigationTitle("Movies")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        LibrarySortMenuButton(
                            sortMenu: LibrarySortMenu(library: .defaultForLibrary),
                            genreMenu: GenreMenu(genres: ["Action", "Drama"], selected: nil),
                            onSelectField: { _ in },
                            onSelectDirection: { _ in },
                            onSelectGenre: { _ in }
                        )
                    }
                }
            }
    }
}
#endif
#endif
