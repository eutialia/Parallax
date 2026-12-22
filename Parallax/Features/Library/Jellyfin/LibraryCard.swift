import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// Shared 16:9 library-banner chrome — the frosted type-glyph chip, an optional name set in text, an
/// optional oversized watermark, and the outer aspect / clip / focus-highlight / shadow chain. The
/// two card flavors (Jellyfin banner, file-server share) differ ONLY in their background field,
/// watermark, and name.
struct LibraryBannerCard<Background: View>: View {
    let text: LibraryCardText
    /// Oversized corner watermark for the self-painted file-server card; nil for banner art.
    let watermark: String?
    @ViewBuilder let background: Background

    var body: some View {
        ZStack(alignment: .topLeading) {
            background
                .overlay(alignment: .bottomTrailing) {
                    if let watermark {
                        // Quiet watermark so the tile doesn't read as a loading placeholder.
                        Image(systemName: watermark)
                            .font(.watermark)
                            .foregroundStyle(Color.watermark)
                            .rotationEffect(.watermark)
                            .offset(x: Space.s16, y: Space.s22)
                    }
                }
            // A frosted type-glyph chip is the one piece of chrome shared across all flavors — a
            // glanceable cue for libraries whose art is a generic collage. Same dark frosted Liquid
            // Glass as the hero's photo-context chrome (this chip floats on artwork too).
            Image(systemName: text.chipSymbol)
                .font(.libraryCardChip).foregroundStyle(Color.onArt)
                .frame(width: IconSize.chip, height: IconSize.chip)
                .glassEffect(.regular.tint(Color.onArtFill), in: .rect(cornerRadius: Radius.chip, style: .continuous))
                .environment(\.colorScheme, .dark)
                .padding(Space.s16)
            // Self-painted cards set the name in text where the banner art would carry it.
            if let drawnName = text.drawnName {
                Text(drawnName)
                    .font(.cardHeaderTitle)
                    .foregroundStyle(Color.label)
                    .lineLimit(LineLimit.title)
                    .padding(Space.s16)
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
        .dropShadow(.card)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.accessibilityLabel)
    }
}

/// One library tile in the Library list. Two flavors share `LibraryBannerCard`'s chrome: a Jellyfin
/// banner, whose server art carries the library name, and a file-server share, which has no banner
/// art and so paints a neutral field with the name set in text. Tapping
/// either drills into the library.
struct LibraryCard: View {
    let entry: LibraryEntry

    var body: some View {
        switch entry.source {
        case .jellyfin(let session):
            LibraryBannerCard(text: LibraryCardText(entry), watermark: nil) {
                MediaImage(jellyfin: entry.collection.imageRef(.primary), session: session,
                           maxWidth: ImageWidth.libraryCard, aspectRatio: MediaImage.landscape)
            }
        case .fileServer:
            LibraryBannerCard(text: LibraryCardText(entry), watermark: "externaldrive.connected.to.line.below.fill") {
                Rectangle().fill(Color.fill)
            }
        }
    }
}
