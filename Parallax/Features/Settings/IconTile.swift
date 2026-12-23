import SwiftUI

/// The picture on a tvOS settings page: a filled tile with a centered glyph, an SF Symbol
/// (`systemImage`) or a template asset (`image`, e.g. the Jellyfin mark). The glyph is sized from
/// the tile, not Dynamic Type, so it can't overflow it.
struct IconTile: View {
    var systemImage: String? = nil
    /// A template image asset for the glyph, used in place of an SF Symbol when set (tinted like the
    /// symbol, so a monochrome template is expected — e.g. `JellyfinGlyph`).
    var image: String? = nil

    private let size = SettingsMetrics.lockupTile

    var body: some View {
        RoundedRectangle(cornerRadius: Radius.iconTile(size), style: .continuous)
            .fill(Color.surface)
            .frame(width: size, height: size)
            .overlay { glyph.foregroundStyle(Color.label) }
    }

    @ViewBuilder
    private var glyph: some View {
        if let image {
            TemplateGlyph(name: image, size: size / 2)
        } else if let systemImage {
            Image(systemName: systemImage)
                .font(.tileSymbol(on: size))
        }
    }
}

/// A template image asset (e.g. `JellyfinGlyph`) drawn so it optically matches an SF Symbol of the same
/// nominal point `size`. A light/sparse mark reads smaller than a solid, often-wide symbol at equal point
/// size, so it renders at `size × Scale.templateGlyph`. This is the ONE place that knows the template-vs-symbol
/// size relationship — callers pass the symbol size they'd use and apply their own `.foregroundStyle`
/// tint. Render-tuned against `externaldrive.badge.wifi` (geometric-mean match). Used by `IconTile`,
/// `SettingsRow`, `ServerIdentityHero`, and `BrandTile`.
struct TemplateGlyph: View {
    let name: String
    let size: CGFloat

    var body: some View {
        let s = size * Scale.templateGlyph
        Image(name).resizable().scaledToFit().frame(width: s, height: s)
    }
}
