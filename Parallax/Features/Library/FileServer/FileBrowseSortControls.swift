import SwiftUI
import ParallaxFileBrowse
import ParallaxFeatures

#if !os(tvOS)
/// iPhone/iPad nav-bar file-server sort menu: the direction tiles and the file-server field set (sort-only — no
/// genre submenu, unlike the Jellyfin `LibrarySortMenuButton`).
struct FileBrowseSortButton: View {
    let menu: BrowseSortMenu
    let onSelectField: (BrowseSort.Field) -> Void
    let onSelectDirection: (BrowseSort.Direction) -> Void

    var body: some View {
        Menu {
            SortMenuSections(menu: menu, onSelectField: onSelectField, onSelectDirection: onSelectDirection)
        } label: {
            Label(BrowseSortMenu.title, systemImage: "arrow.up.arrow.down")
        }
        .accessibilityValue(menu.fieldTitle)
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
    let menu: BrowseSortMenu
    let onSelectField: (BrowseSort.Field) -> Void
    let onSelectDirection: (BrowseSort.Direction) -> Void

    var body: some View {
        #if os(tvOS)
        FileBrowseSortChip(menu: menu, onSelectField: onSelectField, onSelectDirection: onSelectDirection)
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
        // Nothing can move it: the chip is hidden and disabled.
        FileBrowseSortChip(menu: BrowseSortMenu(browse: .default), onSelectField: { _ in }, onSelectDirection: { _ in })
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
    let menu: BrowseSortMenu
    let onSelectField: (BrowseSort.Field) -> Void
    let onSelectDirection: (BrowseSort.Direction) -> Void

    var body: some View {
        Menu {
            Picker(BrowseSortMenu.directionPickerTitle, selection: Binding(get: { menu.direction }, set: onSelectDirection)) {
                ForEach(menu.directions) { option in
                    Label(option.title, systemImage: option.systemImage).tag(option.value)
                }
            }
            .pickerStyle(.inline)
            Picker(BrowseSortMenu.fieldPickerTitle, selection: Binding(get: { menu.field }, set: onSelectField)) {
                ForEach(menu.fields) { option in
                    Text(option.title).tag(option.value)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(BrowseSortMenu.title, systemImage: "arrow.up.arrow.down")
                .labelStyle(.titleAndIcon)
                .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.glass)
        .accessibilityLabel(BrowseSortMenu.title)
    }
}
#endif
