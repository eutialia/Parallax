import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// The reusable artwork atom: the image box plus everything drawn *on* it — the top-right watched
/// badge and an optional bottom shelf footer (caption + progress bar over a frosted blur ramp).
///
/// Always embedded by `MediaTile` (the single tile entry point), which forwards this footer and adds
/// an optional metadata row *underneath* — a tile carries text on the image (footer caption) OR
/// below it (metadata row), never both (see `MediaTile`'s one-text-region law). Presentation only:
/// the caller owns the semantic accessibility — it just needs a label, since the thumbnail alone
/// isn't the whole tile when `MediaTile` wraps it.
extension EnvironmentValues {
    /// The tile stands for what the player is playing: its artwork wears the playing mark.
    @Entry var tileIsPlaying = false
}

extension View {
    /// What is playing, on artwork clipped to `Radius.tile`: a white ring standing off the edge
    /// on iPhone and iPad. On Apple TV the focus lift and `"Playing ·"` caption carry the mark
    /// without conflicting with the native `.borderless` highlight.
    func playingMark(_ isPlaying: Bool) -> some View {
        modifier(PlayingMark(isPlaying: isPlaying))
    }
}

private struct PlayingMark: ViewModifier {
    let isPlaying: Bool

    #if !os(tvOS)
    private static let ringWidth: CGFloat = 2
    private static let ringGap: CGFloat = 2
    #endif

    func body(content: Content) -> some View {
        #if os(tvOS)
        content
        #else
        let inset = Self.ringGap + Self.ringWidth / 2
        content.overlay {
            if isPlaying {
                RoundedRectangle(cornerRadius: Radius.tile + inset, style: .continuous)
                    .stroke(.white, lineWidth: Self.ringWidth)
                    .padding(-inset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        #endif
    }
}

struct MediaThumbnail: View {
    @Environment(\.itemZoomNavigationValue) private var itemZoomNavigation
    @Environment(\.tileIsPlaying) private var isPlaying

    /// The thumbnail's artwork source. Jellyfin items carry their `Session` so `MediaImage` can use
    /// the per-session auth pipeline; other sources (file servers) pass a neutral `ArtworkSource` (a local
    /// thumbnail, or `.none` for the placeholder).
    private enum Artwork {
        case jellyfin(ImageRef?, Session)
        case artwork(ArtworkSource)
    }

    private let artworkSource: Artwork
    let watched: WatchedBadge
    /// The caption and progress bar over the frosted ramp: Home shelves caption it, the series season
    /// rows carry the bar alone, poster grids pass nil.
    let footer: TileText.Footer?
    let aspectRatio: CGFloat
    let maxImageWidth: Int
    /// The point width the thumbnail renders at, when the caller knows it (fixed-width shelves).
    /// Forwarded to `MediaImage` as `renderPointWidth` so the boxed Jellyfin request trims to the
    /// panel's native pixels instead of always fetching the @3x `maxImageWidth`. nil = legacy
    /// behavior (the grid passes nil and keeps requesting `maxImageWidth`).
    let maxImageRenderWidth: CGFloat?
    /// The VoiceOver label for the thumbnail-as-element. `MediaTile` folds the metadata into this;
    /// shelves pass the title.
    let accessibilityLabel: String

    init(
        jellyfin ref: ImageRef?,
        session: Session,
        watched: WatchedBadge = .none,
        footer: TileText.Footer? = nil,
        aspectRatio: CGFloat = MediaImage.poster,
        maxImageWidth: Int = 600,
        maxImageRenderWidth: CGFloat? = nil,
        accessibilityLabel: String
    ) {
        self.artworkSource = .jellyfin(ref, session)
        self.watched = watched
        self.footer = footer
        self.aspectRatio = aspectRatio
        self.maxImageWidth = maxImageWidth
        self.maxImageRenderWidth = maxImageRenderWidth
        self.accessibilityLabel = accessibilityLabel
    }

    /// Source-neutral thumbnail for non-Jellyfin items (file servers): a local thumbnail or the placeholder,
    /// with the same badge/footer chrome as the Jellyfin path.
    init(
        artwork: ArtworkSource,
        watched: WatchedBadge = .none,
        footer: TileText.Footer? = nil,
        aspectRatio: CGFloat = MediaImage.poster,
        maxImageWidth: Int = 600,
        accessibilityLabel: String
    ) {
        self.artworkSource = .artwork(artwork)
        self.watched = watched
        self.footer = footer
        self.aspectRatio = aspectRatio
        self.maxImageWidth = maxImageWidth
        self.maxImageRenderWidth = nil
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        // An overlay, so the footer never sizes the tile: as a sibling it stretched the thumbnail
        // to the height of a taller neighbour in the same grid row.
        artwork
            .overlay(alignment: .bottom) {
                if let footer {
                    shelfArtworkFooter(footer)
                }
            }
            .clipShape(.rect(cornerRadius: Radius.tile))
        // Seating hairline: an inner `separator` stroke so the artwork keeps a defined edge when
        // its own tone melts into the floor (dark poster on graphite, white-heavy poster on paper).
        // Inside the clip (`strokeBorder`) so it hugs the same corner geometry, and adaptive via the
        // token — ink-on-paper by day, white-on-graphite by night — the Apple TV app treatment.
        .overlay {
            RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                .strokeBorder(Color.separator, lineWidth: 1)
        }
        .playingMark(isPlaying)
        // After the clip: the disc rides over the rounded corner instead of being shaved by it.
        .overlay(alignment: .topTrailing) {
            statusBadge
        }
        // tvOS system highlight (specular + parallax) masked to the tile's own corners — pairs with
        // the `.borderless` style the enclosing button wears (`tvPosterButton`).
        .tvPosterHighlight(cornerRadius: Radius.tile)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(watched.accessibilityValue(beside: footer))
    }

    #if os(tvOS)
    private static let badgeDiameter: CGFloat = 36
    private static let badgeInset: CGFloat = 12
    private static let badgeRing: CGFloat = 3
    #else
    private static let badgeDiameter: CGFloat = 22
    private static let badgeInset: CGFloat = 6
    private static let badgeRing: CGFloat = 2
    #endif

    /// Watched marker — Jellyfin's top-corner check, restated quietly: a white check on a dark scrim
    /// disc, hairline-ringed so it separates from light posters without shouting over dark ones.
    /// Mid-watch, the same disc carries a progress ring on its border instead of the check — the
    /// fraction fills the border clockwise, and at 100% the full ring "becomes" the check badge.
    /// Library grids use this; the continue-watching shelves carry footer progress bars instead.
    @ViewBuilder
    private var statusBadge: some View {
        switch watched {
        case .none:
            EmptyView()
        case .inProgress:
            badgeDisc {
                Circle()
                    .trim(from: 0, to: watched.ring ?? 0)
                    .stroke(.white, style: StrokeStyle(lineWidth: Self.badgeRing, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    // Center the arc on the hairline track: inset the path so the stroke straddles
                    // the disc's border instead of clipping at it.
                    .padding(Self.badgeRing / 2)
            }
        case .watched:
            badgeDisc {
                Image(systemName: "checkmark")
                    .font(Font.tileBadgeGlyph)
                    .foregroundStyle(.white)
            }
        }
    }

    private func badgeDisc(@ViewBuilder content: () -> some View) -> some View {
        content()
            .frame(width: Self.badgeDiameter, height: Self.badgeDiameter)
            .background(.black.opacity(0.45), in: .circle)
            .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
            .padding(Self.badgeInset)
            .allowsHitTesting(false)
    }

    /// When a Jellyfin poster tile carries a shelf footer, bake the progressive bottom frost into
    /// the decoded poster bitmap via `TileFooterBlur` (cached once off-main-thread) instead of
    /// mounting a live `.ultraThinMaterial` + `.mask` per tile.
    private var bakedFooterBlur: TileFooterBlur.Preset? {
        guard let footer, case .jellyfin(let ref, _) = artworkSource, ref != nil else { return nil }
        return footer.bakedBlurPreset
    }

    @ViewBuilder
    private func shelfArtworkFooter(_ footer: TileText.Footer) -> some View {
        // A bar-only band (no caption — the series season rows moved their caption to the metadata
        // row below) feathers a shorter ramp; the caption path keeps the full 56pt bleed byte-for-byte.
        let featherBleed = footer.caption == nil ? HomeShelf.footerBarOnlyFeatherBleed : HomeShelf.footerBlurFeatherBleed
        let footerContent = VStack(spacing: 0) {
            Color.clear.frame(height: featherBleed)
            VStack(alignment: .leading, spacing: 5) {
                if let caption = footer.caption {
                    Text(caption)
                        .font(.tileFooterCaption)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let progress = footer.progress {
                    Capsule()
                        .fill(.white.opacity(0.28))
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(.white)
                                .scaleEffect(x: progress, y: 1, anchor: .leading)
                        }
                        .frame(height: 5)
                        .clipShape(.capsule)
                }
            }
            .padding(.horizontal, HomeShelf.footerCaptionInsetX)
            .padding(.bottom, HomeShelf.footerCaptionInsetBottom)
        }
        .frame(maxWidth: .infinity)

        Group {
            if bakedFooterBlur != nil {
                footerContent.background {
                    LinearGradient(
                        colors: [.clear, .black.opacity(HomeShelf.footerScrimOpacity)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            } else {
                footerContent.shelfTileFooterGlass()
            }
        }
        .allowsHitTesting(false)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    @ViewBuilder
    private var mediaImage: some View {
        switch artworkSource {
        case .jellyfin(let ref, let session):
            MediaImage(
                jellyfin: ref,
                session: session,
                maxWidth: maxImageWidth,
                aspectRatio: aspectRatio,
                renderPointWidth: maxImageRenderWidth,
                footerBlur: bakedFooterBlur
            )
        case .artwork(let source):
            MediaImage(artwork: source, maxWidth: maxImageWidth, aspectRatio: aspectRatio)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        let image = mediaImage

        if let itemZoomNavigation {
            image.itemZoomTransitionSource(itemZoomNavigation)
        } else {
            image
        }
    }
}

#if DEBUG
/// The atom's two shelf footers (caption + progress, and caption-only) plus the standalone watched
/// check — the shapes the Home / Series-detail shelves render. Over the gray placeholder the
/// frosted ramp has no artwork to blur, but the scrim + caption + bar layout is verifiable here
/// without a `Session`.
#Preview("Thumbnail footer + badge", traits: .sizeThatFitsLayout) {
    HStack(spacing: 16) {
        // Explicit height boxes, like the real shelves: the footer's bottom-pinning frame is
        // vertically greedy, so a width-only frame lets the tile stretch to whatever the canvas
        // proposes (the field floor's ignoresSafeArea proposes the whole screen here).
        MediaThumbnail(
            artwork: .none,
            footer: TileText.onArt("", caption: "S1 E2 · 22 min left", progress: 0.4).footer,
            aspectRatio: MediaImage.poster,
            accessibilityLabel: "Continue watching"
        )
        .frame(width: 150, height: 225)
        MediaThumbnail(
            artwork: .none,
            footer: TileText.onArt("", caption: "S1 E3 · 45 min", progress: nil).footer,
            aspectRatio: MediaImage.poster,
            accessibilityLabel: "Next up"
        )
        .frame(width: 150, height: 225)
        MediaThumbnail(
            artwork: .none,
            watched: .watched,
            aspectRatio: MediaImage.landscape,
            accessibilityLabel: "Watched episode"
        )
        .frame(width: 240, height: 135)
    }
    .padding()
    // The field floor, not flat background: the gray placeholder on the paper/graphite field is
    // the tone-on-tone worst case the seating hairline exists for — this preview proves it holds.
    .screenFloor()
}
#endif
