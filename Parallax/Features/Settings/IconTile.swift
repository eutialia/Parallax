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
/// tint. Render-tuned against `externaldrive.badge.wifi` (geometric-mean match; see the `Source row
/// glyphs` preview). Used by `IconTile`, `SettingsRowLabel`, `ServerIdentityHero`, and `BrandTile`.
struct TemplateGlyph: View {
    let name: String
    let size: CGFloat

    var body: some View {
        let s = size * Scale.templateGlyph
        Image(name).resizable().scaledToFit().frame(width: s, height: s)
    }
}

#if DEBUG
/// Source-glyph optical-match guard (end-to-end, through `TemplateGlyph`): the Jellyfin row (template
/// `image`) above the SMB row (`externaldrive.badge.wifi` symbol), both at `iconSize: 22`. The Jellyfin
/// mark is a light outline triangle, so it must read the SAME size as the wide solid drive by EYE —
/// `TemplateGlyph` renders the `image` ~1.1× the symbol size to achieve that. If the scale or the asset
/// drifts, the two leading glyphs visibly mismatch here.
#Preview("Source row glyphs ·", traits: .fixedLayout(width: 560, height: 220)) {
    VStack(spacing: 0) {
        SettingsListRow(image: "JellyfinGlyph", iconSize: 22, title: "Jellyfin Server",
                        subtitle: "Sign in to your media server", accessory: .chevron)
        SettingsListRow(systemImage: "externaldrive.badge.wifi", iconSize: 22, title: "Network Share",
                        subtitle: "Connect over SMB to a shared folder", accessory: .chevron)
    }
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .screenFloor()
    .preferredColorScheme(.dark)
}
#endif
