import SwiftUI

extension View {
    /// Continue Watching / Next Up — TV-style footer: a frosted blur that **ramps up**
    /// toward the caption (poster stays crisp at the top edge, fully frosted at the
    /// bottom) plus a darkening scrim for legibility. Pair with
    /// `HomeShelf.footerBlurFeatherBleed`.
    func shelfTileFooterGlass() -> some View {
        background {
            // Masking a real blurring material *is* a progressive blur: clear mask
            // regions show the sharp poster, opaque regions show full frost, and the
            // alpha ramp between them is the feather. (`.glassEffect(.clear)` barely
            // blurs — that's the flat, muddy band this replaces.) Pinned dark so the
            // material resolves to its dark frosted variant over photography.
            Rectangle()
                .fill(.tileFooter)
                .mask(LinearGradient(gradient: .footerFrost, startPoint: .top, endPoint: .bottom))
                .overlay {
                    LinearGradient(gradient: .footerScrim, startPoint: .top, endPoint: .bottom)
                }
        }
        .environment(\.colorScheme, .dark)
    }
}

#if DEBUG
/// Standalone footer-blur preview tile (no `Session`/network), so the progressive
/// frost is verifiable in `RenderPreview` over a busy stand-in backdrop.
private struct ShelfFooterPreviewTile: View {
    let caption: String
    let progress: Double

    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [.orange, .pink, .indigo, .green],
                           startPoint: .top, endPoint: .bottom)
                .overlay(
                    Image(systemName: "rays")
                        .resizable().scaledToFill()
                        .foregroundStyle(.white.opacity(0.35))
                )
            VStack(spacing: 0) {
                Color.clear.frame(height: HomeShelf.footerBlurFeatherBleed)
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text(caption)
                        .font(.tileFooterCaption)
                        .foregroundStyle(.white)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.onArtTrack)
                            Rectangle().fill(.white).frame(width: geo.size.width * progress)
                        }
                    }
                    .frame(height: 5)
                    .clipShape(.capsule)
                }
                .padding(.horizontal, HomeShelf.footerCaptionInsetX)
                .padding(.bottom, HomeShelf.footerCaptionInsetBottom)
            }
            .frame(maxWidth: .infinity)
            .shelfTileFooterGlass()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(width: HomeShelf.tileWidth, height: HomeShelf.tileWidth / MediaImage.poster)
        .clipShape(.rect(cornerRadius: Radius.tile))
    }
}

#Preview("Shelf footer · progressive blur") {
    HStack(spacing: 16) {
        ShelfFooterPreviewTile(caption: "S1 · E2 · 22 min left", progress: 0.4)
        ShelfFooterPreviewTile(caption: "132 min left", progress: 0.7)
    }
    .padding()
    .background(Color.background)
}
#endif
