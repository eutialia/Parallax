import SwiftUI

/// The picture over a sign-in page's title: the installed app's icon, or a symbol, on a rounded plate.
struct BrandTile: View, Equatable {
    /// The tile's contents: the real app icon (sign-in / settings) or a symbol glyph.
    enum Glyph: Equatable {
        /// The app's icon artwork (`BrandIcon` asset — light = Paper, dark = Graphite), clipped to
        /// the rounded tile so the mark reads as the installed app icon.
        case brandIcon
        /// An SF Symbol on the solid `label` tile.
        case symbol(String)
        /// A template image asset on the solid `label` tile (e.g. `JellyfinGlyph`), drawn like a symbol.
        case templateImage(String)
    }

    let glyph: Glyph
    /// The ambient color scheme, passed IN as a value (NOT read from `@Environment` here) so it's part
    /// of the identity `.equatable()` compares. The `brandIcon` variant is chosen by INVERTING this; if
    /// it were a hidden `@Environment` read, the `.equatable()` short-circuit below would skip the body
    /// on an appearance flip and freeze the icon on the stale variant. Callers pass their own
    /// `@Environment(\.colorScheme)`, so they (not the equatable-gated tile) re-render on the change.
    var colorScheme: ColorScheme

    private var size: CGFloat { SettingsMetrics.lockupTile }
    private var cornerRadius: CGFloat { Radius.iconTile(size) }

    // Equatable on the VALUE inputs (glyph, colorScheme — everything the body reads): the tile is
    // identical across every focus move AND every settings nav push on the same screen, so `.equatable()`
    // lets SwiftUI skip re-rendering it. Otherwise a tvOS focus/transition recompute tears down and
    // re-decodes the multi-variant `BrandIcon` asset — a one-frame blank that reads as the icon
    // "flashing". `colorScheme` IS compared, so a real appearance change still re-renders (focus moves
    // don't change it, so the flash fix holds).
    static func == (lhs: BrandTile, rhs: BrandTile) -> Bool {
        lhs.glyph == rhs.glyph && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        tile
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            // A hairline border crisps the tile edge — the same edge the Home Screen draws around
            // installed icons — on top of the contrasting ground the `tile` itself resolves.
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .hairline(.glassBorder)
            )
            // No decorative shadow: depth in Parallax is glass + scrim, never shadow stacking off
            // media (DESIGN.md). The hairline border + the colorScheme-inverted icon ground already
            // separate the plate from the flat floor.
    }

    @ViewBuilder
    private var tile: some View {
        switch glyph {
        case .brandIcon:
            Image("BrandIcon")
                .resizable()
                .aspectRatio(contentMode: .fill)
                // Match the current appearance so the tile shows the SAME variant as the installed app
                // icon — Paper by day, Graphite by night — rather than inverting (which read as the
                // wrong icon for the mode). The dark Graphite ground does sit close to `Color.background`,
                // so the hairline border below carries the tile edge in dark mode.
                .environment(\.colorScheme, colorScheme)
        case .symbol(let name):
            // The outer `.clipShape` rounds this fill, so the tile draws a flat label color here
            // rather than re-stating the same rounded rectangle.
            Color.label
                .overlay {
                    Image(systemName: name)
                        .font(.tileSymbol(on: size))
                        .foregroundStyle(Color.background)
                }
        case .templateImage(let name):
            // Same inverted treatment as `.symbol`, for a template asset (e.g. `JellyfinGlyph`). A light
            // template mark must out-size a symbol to read equal, so the symbol case's glyph
            // becomes a `TemplateGlyph` at the same size (which applies the optical upsize).
            Color.label
                .overlay {
                    TemplateGlyph(name: name, size: size / 2)
                        .foregroundStyle(Color.background)
                }
        }
    }
}

#if DEBUG
/// The icon's own ground matches the dark floor, so in dark its edge is only the hairline.
#Preview("Brand tiles", traits: .sizeThatFitsLayout, arguments: [ColorScheme.dark, .light]) { scheme in
    HStack(spacing: Space.s30) {
        BrandTile(glyph: .brandIcon, colorScheme: scheme)
        BrandTile(glyph: .symbol("lock.fill"), colorScheme: scheme)
        BrandTile(glyph: .templateImage("JellyfinGlyph"), colorScheme: scheme)
    }
    .padding(Space.s40)
    .background(Color.background)
    .preferredColorScheme(scheme)
}
#endif
