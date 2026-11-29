import SwiftUI
import ParallaxFileBrowse

/// One vocabulary for the file-server browse sort UI on every platform — the iOS nav-bar button and the
/// tvOS in-content chip read the same field names and the same human direction pairs, so "Newest"
/// means the same thing everywhere or nowhere. The file-server sibling of `LibrarySortVocabulary`; the two
/// stay separate because their fields are different domains (a file server has only what the filesystem
/// records: a name and two timestamps).
enum FileBrowseSortVocabulary {
    /// Human-language direction pair for a field — what ascending/descending MEAN for it, natural
    /// order first. Shares the generic `SortDirectionOption` shape with `LibrarySortVocabulary`.
    typealias DirectionOption = SortDirectionOption<BrowseSort.Direction>

    static func label(for field: BrowseSort.Field) -> String {
        switch field {
        case .name: "Name"
        case .dateModified: "Date Modified"
        case .dateCreated: "Date Created"
        }
    }

    static func directionOptions(for field: BrowseSort.Field) -> [DirectionOption] {
        switch field {
        case .name:
            [
                DirectionOption(title: "A to Z", icon: "a.square", direction: .ascending),
                DirectionOption(title: "Z to A", icon: "z.square", direction: .descending),
            ]
        case .dateModified, .dateCreated:
            [
                DirectionOption(title: "Newest", icon: "clock", direction: .descending),
                DirectionOption(title: "Oldest", icon: "clock.arrow.circlepath", direction: .ascending),
            ]
        }
    }
}

#if !os(tvOS)
/// iPhone/iPad nav-bar file-server sort menu: the direction tiles and the file-server field set (sort-only — no
/// genre submenu, unlike the Jellyfin `LibrarySortMenuButton`).
struct FileBrowseSortButton: View {
    let field: BrowseSort.Field
    let direction: BrowseSort.Direction
    let onSelectField: (BrowseSort.Field) -> Void
    let onSelectDirection: (BrowseSort.Direction) -> Void

    var body: some View {
        Menu {
            SortMenuSections(fields: BrowseSort.Field.allCases, field: field,
                             fieldLabel: FileBrowseSortVocabulary.label(for:),
                             directionOptions: FileBrowseSortVocabulary.directionOptions(for: field),
                             direction: direction,
                             onSelectField: onSelectField, onSelectDirection: onSelectDirection)
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityValue(FileBrowseSortVocabulary.label(for: field))
    }
}
#endif

/// The tvOS in-content sort row: the chip centered above the wall, carrying the shared chip-row
/// padding pair and the focus section that lets Up from any poster column divert to it. Toolbar
/// items can't join the tvOS focus engine, so Sort rides inside the focusable scroll (iPhone/iPad
/// keep it in the nav bar, so this is empty there — the type exists on both platforms so callers
/// need no `#if` of their own).
///
/// It's a view rather than a method on `FileBrowseView` so the skeleton↔wall parity preview renders
/// the SHIPPING row in its loaded half instead of omitting it: without it the preview's loaded
/// tiles started ~104pt above the skeleton's and the render certified a screen the app never draws.
/// `FileBrowseSortChipSkeleton` stands in for exactly this row.
struct FileBrowseSortHeader: View {
    @Binding var field: BrowseSort.Field
    @Binding var direction: BrowseSort.Direction

    var body: some View {
        #if os(tvOS)
        FileBrowseSortChip(field: $field, direction: $direction)
            .frame(maxWidth: .infinity, alignment: .center)
            // The shared chip-row tokens (not raw Space values): `FileBrowseSortChipSkeleton` reads
            // the same pair, so the skeleton→chip swap stays coupled by compiler.
            .padding(.top, AppLayout.chipRowTopPadding)
            .padding(.bottom, AppLayout.chipRowBottomClearance)
            .tvFocusSection()
        #else
        EmptyView()
        #endif
    }
}

/// The sort chip's first-load stand-in — the REAL `FileBrowseSortChip`, `.hidden()` under a flat
/// capsule (`skeletonStandIn`), so the row `FileBrowseLoadingSkeleton` reserves is the shipping
/// control's footprint (a native `.glass` Menu sized by its own label and type ramp) instead of a
/// hand-guessed capsule. It carries the chip row's padding pair too, exactly as
/// `FileBrowseView.sortHeader` does. The same pattern the library header uses — there via
/// `\.redactionReasons`, because there the skeleton renders the whole live header and only the chips
/// swap; here the wrapper IS the placeholder, so it applies the stand-in directly.
///
/// Redaction is deliberately NOT used: it masks the label's glyphs but leaves the `.glass` capsule
/// on, and `skeletonShimmer()` masks with a second copy of its content — the material composited
/// twice and the row read as a dimmed live chip, not a flat bar.
///
/// `.disabled(true)` is load-bearing: a placeholder that takes tvOS focus is a bug, and disabled
/// controls are skipped by the focus engine. (The hidden chip couldn't take focus anyway — hidden
/// views "can't receive or respond to interactions" — but the guard is cheap and states the intent.)
/// No `.allowsHitTesting(false)`: it's unreliable on tvOS and `.disabled` already blocks activation.
///
/// Empty on iPhone/iPad — sort lives in the nav bar there, so the content has no chip row to
/// reserve. The type exists on both platforms so the skeleton needs no `#if` of its own.
struct FileBrowseSortChipSkeleton: View {
    var body: some View {
        #if os(tvOS)
        // Constant bindings, not `@State`: nothing can move them — the chip is hidden and disabled.
        FileBrowseSortChip(
            field: .constant(BrowseSort.default.field),
            direction: .constant(BrowseSort.default.direction)
        )
        .skeletonStandIn(in: Capsule())
        .disabled(true)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, AppLayout.chipRowTopPadding)
        .padding(.bottom, AppLayout.chipRowBottomClearance)
        #else
        EmptyView()
        #endif
    }
}

#if os(tvOS)
/// tvOS in-content file-server sort chip — toolbar items can't join the focus engine on tvOS, so the
/// control rides inside the scrollable content (`FileBrowseView.sortHeader`, centered above the
/// grid). Mirrors the `LibraryGridView` header chip: an untinted native `.glass` Menu with inline
/// pickers (a tint recolors the tvOS focus platter, see `libraryHeaderMenu`).
struct FileBrowseSortChip: View {
    @Binding var field: BrowseSort.Field
    @Binding var direction: BrowseSort.Direction

    var body: some View {
        Menu {
            Picker("Order", selection: $direction) {
                ForEach(FileBrowseSortVocabulary.directionOptions(for: field), id: \.direction) { option in
                    Label(option.title, systemImage: option.icon).tag(option.direction)
                }
            }
            .pickerStyle(.inline)
            Picker("Sort By", selection: $field) {
                ForEach(BrowseSort.Field.allCases, id: \.self) { f in
                    Text(FileBrowseSortVocabulary.label(for: f)).tag(f)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
                .labelStyle(.titleAndIcon)
                .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.glass)
        .accessibilityLabel("Sort")
    }
}
#endif
