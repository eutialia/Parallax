import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// Shared 16:9 library-banner chrome — the frosted type-glyph chip, an optional name set in text, an
/// optional oversized watermark, and the outer aspect / clip / focus-highlight / shadow chain. The
/// three card flavors (Jellyfin banner, SMB library, the virtual Favorites grid) differ ONLY in their
/// background field, chip/watermark glyph, and name, so they compose this instead of each re-rolling
/// ~35 lines of identical chrome (which previously drifted across `LibraryCard` and `FavoritesCard`).
struct LibraryBannerCard<Background: View>: View {
    let text: LibraryCardText
    /// Oversized corner watermark for the self-painted cards (SMB / Favorites); nil for banner art.
    let watermark: (glyph: String, size: CGFloat)?
    @ViewBuilder let background: Background

    var body: some View {
        ZStack(alignment: .topLeading) {
            background
                .overlay(alignment: .bottomTrailing) {
                    if let watermark {
                        // Quiet watermark so the tile doesn't read as a loading placeholder.
                        Image(systemName: watermark.glyph)
                            .font(.system(size: watermark.size))
                            .foregroundStyle(Color.label.opacity(0.07))
                            .rotationEffect(.degrees(-10))
                            .offset(x: 16, y: 22)
                    }
                }
            // A frosted type-glyph chip is the one piece of chrome shared across all flavors — a
            // glanceable cue for libraries whose art is a generic collage. Same dark frosted Liquid
            // Glass as the hero's photo-context chrome (this chip floats on artwork too).
            Image(systemName: text.chipSymbol)
                .scaledFont(16, relativeTo: .headline, weight: .semibold).foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .glassEffect(.regular.tint(Color.heroGlass), in: .rect(cornerRadius: Radius.chip, style: .continuous))
                .environment(\.colorScheme, .dark)
                .padding(Space.s14)
            // Self-painted cards set the name in text where the banner art would carry it.
            if let drawnName = text.drawnName {
                Text(drawnName)
                    .scaledFont(22, relativeTo: .title3, weight: .bold)
                    .foregroundStyle(Color.label)
                    .lineLimit(2)
                    .padding(Space.s14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        // Pin to the banner aspect so a library with no Primary image keeps full height (and a tappable
        // contentShape) instead of collapsing.
        .aspectRatio(MediaImage.landscape, contentMode: .fit)
        .clipShape(.rect(cornerRadius: Radius.card))
        .contentShape(.rect(cornerRadius: Radius.card))
        // tvOS system highlight masked to the banner's corners — pairs with `.borderless` (`tvPosterButton`).
        .tvPosterHighlight(cornerRadius: Radius.card)
        // The single sanctioned chrome shadow (DESIGN.md shadow vocabulary), under 16:9 banners.
        .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.accessibilityLabel)
    }
}

/// One library tile in the Library list. Two flavors share `LibraryBannerCard`'s chrome: a Jellyfin
/// banner, whose server art carries the library name, and a file-server share, which has no banner
/// art and so paints a neutral field (matching `FavoritesCard`) with the name set in text. Tapping
/// either drills into the library.
struct LibraryCard: View {
    let entry: LibraryEntry

    var body: some View {
        switch entry.source {
        case .jellyfin(let session):
            LibraryBannerCard(text: LibraryCardText(entry), watermark: nil) {
                MediaImage(jellyfin: entry.collection.imageRef(.primary), session: session,
                           maxWidth: 1200, aspectRatio: MediaImage.landscape)
            }
        case .fileServer:
            LibraryBannerCard(text: LibraryCardText(entry), watermark: ("externaldrive.connected.to.line.below.fill", 92)) {
                Rectangle().fill(Color.fill)
            }
        }
    }
}
