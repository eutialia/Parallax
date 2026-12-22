import SwiftUI

/// Renders a decoded BlurHash as a placeholder — or the flat `Color.artworkPlaceholder` when the
/// hash is malformed. Drawn behind the real artwork by `MediaImage`, it pins the cell's box and the
/// loaded image crossfades on top. Works identically on iOS and tvOS (`UIImage` is the shared
/// currency; nothing here touches iOS-only API).
///
/// LAYOUT-NEUTRAL BY CONSTRUCTION: the layout element is a `Color` — flexible in both axes, tiny
/// ideal size — exactly like the flat placeholder this view replaces; the decoded image is painted
/// as a clipped overlay that can never answer a layout proposal. A bare `.resizable().fill` image
/// here once let the raster's own shape leak into `MediaImage`'s boxed/fill sizing under width-only
/// proposals — posters squared off, hero bands inflated past the screen, shelf tiles stretched
/// (device-reproduced 2026-07-18). The blur is paint, never geometry.
struct BlurHashPlaceholder: View {
    let hash: String
    /// The box shape the blur will back (width ÷ height), used only to pick the decode raster's
    /// proportions so the overlay's cover-crop discards nothing meaningful. NOT a layout input.
    var aspectRatio: CGFloat = MediaImage.poster

    var body: some View {
        Color.artworkPlaceholder
            .overlay {
                if let image = BlurHashImageCache.shared.image(for: hash, aspectRatio: aspectRatio) {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .accessibilityIgnoresInvertColors()
                }
            }
            .clipped()
    }
}

#if DEBUG
#Preview("BlurHash vs flat placeholder") {
    // Known-good sample hashes (from the BlurHash reference set) so the visual win is inspectable
    // without a live server: each poster box compares a decoded blur against the flat gray fill.
    let hashes = [
        "LEHLh[WB2yk8pyoJadR*.7kCMdnj",
        "LGF5]+Yk^6#M@-5c,1J5@[or[Q6.",
        "L6Pj0^jE.AyE_3t7t7R**0o#DgR4",
        "LKO2?U%2Tw=w]~RBVZRi};RPxuwH",
    ]
    return VStack(spacing: 16) {
        HStack(spacing: 12) {
            posterBox { Color.artworkPlaceholder }
            ForEach(hashes, id: \.self) { hash in
                posterBox { BlurHashPlaceholder(hash: hash) }
            }
        }
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.background)
}

@ViewBuilder
private func posterBox<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    content()
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
        .frame(width: 110)
        .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
}

/// Layout-neutrality regression proof — the 2026-07-18 device breakage. Reproduces `MediaImage`'s
/// `.boxed` composition (`placeholder.overlay{}.aspectRatio(_, .fit)`) under a WIDTH-ONLY proposal
/// (plain VStack, no height constraint): exactly where a placeholder with intrinsic geometry let the
/// decoded raster dictate the box (posters squared, cells inflated). Every tile here must render at
/// its labeled aspect — a square "2:3" tile means the leak is back. The renders-only harness never
/// caught it because previews without a server exercise the flat-Color branch alone.
#Preview("BlurHash · boxed layout proof", traits: .fixedLayout(width: 560, height: 420)) {
    let hash = "LGF5]+Yk^6#M@-5c,1J5@[or[Q6."
    HStack(alignment: .top, spacing: 20) {
        ForEach(
            [("2:3 poster", 2.0 / 3.0), ("16:9 landscape", 16.0 / 9.0), ("1:1 square", 1.0)],
            id: \.0
        ) { label, ratio in
            VStack(spacing: 8) {
                BlurHashPlaceholder(hash: hash, aspectRatio: ratio)
                    .overlay { EmptyView() }
                    .aspectRatio(ratio, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
                    .frame(width: 150)
                Text(label)
                    .font(.rowSubtitle)
                    .foregroundStyle(Color.secondaryLabel)
            }
        }
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Color.background)
}
#endif
