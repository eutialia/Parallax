import SwiftUI
import ParallaxJellyfin
import ParallaxCore
import ParallaxFeatures

/// Fixed-scale caption fonts injected by the player shelf so cards inside the player follow
/// `PlayerMetrics` rather than Dynamic Type (while library tiles keep `nil` → Dynamic Type).
struct TileCaptionFonts: Equatable {
    let title: Font
    let detail: Font

    static func player(_ metrics: PlayerMetrics) -> TileCaptionFonts {
        TileCaptionFonts(
            title: .player(metrics.shelfTitleFontSize, weight: .medium),
            detail: .player(metrics.shelfDetailFontSize)
        )
    }
}

extension EnvironmentValues {
    /// Overrides `MediaTile`'s metadata row fonts when hosted inside the player shelf.
    @Entry var tileCaptionFonts: TileCaptionFonts? = nil
}

/// The single artwork-tile entry point: a `MediaThumbnail` (artwork + watched badge) and, when its
/// `TileText` puts the title under the art, a metadata row below it (title + a two-ended detail
/// line). What it reads, on the art or under it, is the `TileText`'s: Jellyfin poster grids show the
/// thumbnail alone (the poster carries identity), Home shelves caption the art, and the series
/// season rows and file servers set the title row under it.
struct MediaTile: View {
    let text: TileText
    /// Built once at init: MediaTile is just this thumbnail plus the metadata row, so it stores the
    /// constructed `MediaThumbnail` instead of re-deriving an artwork enum that mirrors the one
    /// MediaThumbnail already owns.
    private let thumbnail: MediaThumbnail

    init(
        text: TileText,
        imageRef: ImageRef?,
        session: Session,
        watched: WatchedBadge = .none,
        aspectRatio: CGFloat = MediaImage.poster,
        maxImageWidth: Int = 600,
        maxImageRenderWidth: CGFloat? = nil
    ) {
        self.text = text
        self.thumbnail = MediaThumbnail(
            jellyfin: imageRef, session: session,
            watched: watched, footer: text.footer, aspectRatio: aspectRatio, maxImageWidth: maxImageWidth,
            maxImageRenderWidth: maxImageRenderWidth,
            accessibilityLabel: text.accessibilityLabel
        )
    }

    /// Source-neutral tile for non-Jellyfin items (file servers): a local thumbnail or the placeholder, with
    /// the same chrome as the Jellyfin tile and the metadata row the file-server grid populates.
    init(
        text: TileText,
        artwork: ArtworkSource,
        watched: WatchedBadge = .none,
        aspectRatio: CGFloat = MediaImage.poster,
        maxImageWidth: Int = 600
    ) {
        self.text = text
        self.thumbnail = MediaThumbnail(
            artwork: artwork,
            watched: watched, footer: text.footer, aspectRatio: aspectRatio, maxImageWidth: maxImageWidth,
            accessibilityLabel: text.accessibilityLabel
        )
    }

    /// Gap between the thumbnail and its metadata row — shared with `MediaTileSkeleton` so the
    /// loading→loaded swap doesn't shift the grid.
    static let metadataGap: CGFloat = Space.s8

    /// Gap between the row's two lines, shared with `MediaTileSkeleton`. The LINE HEIGHTS used to
    /// live here too, as hand-measured constants (19 / 12) — right only at the default Dynamic Type
    /// size, and wrong by 30pt at AX3 (render-measured). The skeleton takes its line boxes from
    /// `metadataTitleFont` / `metadataDetailFont` now, so nothing here has a size to drift.
    static let metadataLineSpacing: CGFloat = 2

    /// The row's two type tiers, named so `MediaTileSkeleton` reserves the SAME line boxes at every
    /// Dynamic Type size and on the tvOS ramp — the fonts are the contract, not a measurement of them.
    static let metadataTitleFont: Font = .subheadline.weight(.medium)
    static let metadataDetailFont: Font = .caption2

    var body: some View {
        // The tvOS focus highlight + zoom transition live on the thumbnail (inside MediaThumbnail),
        // not this stack — the poster lifts on focus while the metadata row stays as supporting
        // text beneath it. This contained form is always a SINGLE view, so callers may attach
        // `.task`/`contentShape`/etc. freely; a tvOS `.borderless` button label that wants the
        // native caption-avoidance nudge uses `lockup()` instead. `TileContainedStack` is the same
        // composition `TileLockup`'s iOS form renders, so the plain and `.lockup()` paths can't drift.
        TileContainedStack(artwork: thumbnail) {
            if text.showsTitleUnderArt {
                metadataRow
            }
        }
    }

    /// The `.borderless` button-label form. On tvOS it emits the thumbnail and metadata row as
    /// SIBLING label children — the lockup layout slides the text out of the lifted image's way
    /// only when the text is its own label child; wrapped in the contained VStack it sat dead
    /// still and the focused still landed on the title (device-verified on Apple TV,
    /// 2026-07). The style owns the thumbnail↔text gap and its focus motion, so `metadataGap` is
    /// the iOS metric only — a tvOS PLACEHOLDER can't reserve it either and builds this same
    /// lockup instead (`MediaTileSkeleton`). iOS resolves to the contained form.
    ///
    /// Use ONLY as a Button label: the tvOS multi-view body is Group-transparent, so a modifier
    /// applied to a `Lockup` distributes onto EACH sibling (`.task` would run twice), and outside
    /// a lockup-managing button nothing supplies the thumbnail↔text gap.
    func lockup() -> Lockup { Lockup(tile: self) }

    /// Lockup whose artwork loads asynchronously (the file-server frame-grab tiles): the task rides ONLY
    /// the thumbnail sibling — attached to the whole tuple-transparent Lockup it would distribute
    /// onto every sibling and fetch twice (the reason `FileThumbnailTile` was stuck with the
    /// contained form, costing it the tvOS caption nudge).
    func lockup(
        thumbnailTaskID: AnyHashable,
        thumbnailTask: @escaping @MainActor () async -> Void
    ) -> Lockup {
        Lockup(tile: self, thumbnailTaskID: thumbnailTaskID, thumbnailTask: thumbnailTask)
    }

    struct Lockup: View {
        let tile: MediaTile
        /// See `lockup(thumbnailTaskID:thumbnailTask:)` — a per-thumbnail async load, kept OFF the
        /// tuple so it runs once.
        var thumbnailTaskID: AnyHashable? = nil
        var thumbnailTask: (@MainActor () async -> Void)? = nil

        // The tvOS-sibling / iOS-contained split lives in `TileLockup`. The thumbnail and metadata
        // row already own their own accessibility (MediaThumbnail folds the label; `metadataRow` is
        // `.accessibilityHidden`), so `.childrenOwn` — the lockup adds no a11y. The optional load
        // rides the thumbnail sibling on tvOS (once) and the whole contained tile on iOS.
        var body: some View {
            TileLockup(
                artwork: tile.thumbnail,
                caption: {
                    if tile.text.showsTitleUnderArt {
                        tile.metadataRow
                    }
                },
                taskID: thumbnailTaskID,
                task: thumbnailTask
            )
        }
    }

    private var metadataRow: some View { Self.metadataRow(text) }

    /// The title row under the art, for a caption drawn beside art that isn't a `MediaThumbnail`.
    static func metadataRow(_ text: TileText) -> some View {
        TileMetadataRow(text: text)
    }
}

private struct TileMetadataRow: View {
    let text: TileText
    @Environment(\.tileCaptionFonts) private var captionFonts

    var body: some View {
        VStack(alignment: .leading, spacing: MediaTile.metadataLineSpacing) {
            Text(text.title)
                .font(captionFonts?.title ?? MediaTile.metadataTitleFont)
                .foregroundStyle(Color.label)
                // A file's name takes up to two lines, enough to reach the episode number a
                // release name opens with.
                .lineLimit(text.titleIsFileName ? 2 : 1)
            if let line = text.line {
                HStack(spacing: Space.s8) {
                    if let leading = line.leading {
                        Text(leading).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let trailing = line.trailing {
                        // The trailing slot holds short fixed facts (duration, "22 min left");
                        // under compression the leading text truncates, this never does.
                        Text(trailing).lineLimit(1).layoutPriority(1)
                    }
                }
                .font(captionFonts?.detail ?? MediaTile.metadataDetailFont)
                .foregroundStyle(Color.secondaryLabel)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}

#if DEBUG
/// Badge legibility on the placeholder field (worst case: a light poster — the hairline ring is
/// what separates the disc there) and the progress ring at the tricky fractions: barely started
/// (floored arc), the half mark, and almost-done next to the full check it morphs into.
#Preview("Watched badge", traits: .sizeThatFitsLayout) {
    let session = Session.preview
    return HStack(spacing: 16) {
        MediaTile(text: .poster("Just started"), imageRef: nil, session: session, watched: .inProgress(0.02))
            .frame(width: 140)
        MediaTile(text: .poster("Halfway"), imageRef: nil, session: session, watched: .inProgress(0.5))
            .frame(width: 140)
        MediaTile(text: .poster("Almost done"), imageRef: nil, session: session, watched: .inProgress(0.92))
            .frame(width: 140)
        MediaTile(text: .poster("Watched"), imageRef: nil, session: session, watched: .watched)
            .frame(width: 140)
        MediaTile(text: .poster("Unwatched"), imageRef: nil, session: session)
            .frame(width: 140)
    }
    .padding()
    .background(Color.background)
}

/// The file-server landscape tile with its metadata row: filename on top, then file size (leading) and
/// duration (trailing) beneath, under a 16:9 frame-grab placeholder. Second tile is the cached/old
/// case — size only, no duration resolved yet.
#Preview("SMB metadata row", traits: .sizeThatFitsLayout) {
    HStack(spacing: 16) {
        MediaTile(
            text: .underArt("The Grand Budapest Hotel (2014)", leading: "1.4 GB", trailing: "1h 39m"),
            artwork: .none,
            aspectRatio: MediaImage.landscape
        )
        .frame(width: 280)
        MediaTile(
            text: .underArt("Sintel.2010.1080p", leading: "2.1 GB", trailing: nil),
            artwork: .none,
            watched: .inProgress(0.3),
            aspectRatio: MediaImage.landscape
        )
        .frame(width: 280)
    }
    .padding()
    .background(Color.background)
}

/// The series season-row hybrid: landscape artwork with a BAR-ONLY footer (the one-text-region law —
/// no on-image caption) and the metadata row below carrying the indexed episode title + "min left".
/// First tile is mid-watch (progress band + "22 min left"); second is unwatched (nil progress ⇒ no
/// footer band at all, and the full runtime "45 min"). Explicit-height boxes like MediaThumbnail's
/// footer preview: the footer's bottom-pinning frame is vertically greedy, so a fixed 135pt image
/// row (16:9 at width 240) keeps the tile from stretching to fill the canvas — the real season shelf
/// gets this hug from `MetadataRow`'s enclosing scroll. Render on an iOS destination.
#Preview("Season row tile", traits: .sizeThatFitsLayout) {
    HStack(alignment: .top, spacing: 16) {
        MediaTile(
            text: .underArt("E3 · The One With the Embryos", leading: "22 min left", trailing: nil, progress: 0.4),
            artwork: .none,
            aspectRatio: MediaImage.landscape
        )
        .frame(width: 240, height: 178)
        MediaTile(
            text: .underArt("E4 · The One With the Screamer", leading: "45 min", trailing: nil),
            artwork: .none,
            aspectRatio: MediaImage.landscape
        )
        .frame(width: 240, height: 178)
    }
    .padding()
    .background(Color.background)
}

/// Shift-free check for the file-server grid: the skeleton's reserved metadata band (left) must match the
/// loaded `MediaTile.metadataRow` height (right) so the load→loaded swap doesn't jump. Render on an
/// iOS destination and confirm the thumbnail bottoms and the text bands below them line up.
#Preview("SMB skeleton ↔ loaded parity", traits: .sizeThatFitsLayout) {
    HStack(alignment: .top, spacing: 16) {
        MediaTileSkeleton(aspectRatio: MediaImage.landscape, metadataLines: 2)
            .frame(width: 280)
        MediaTile(
            text: .underArt("The Grand Budapest Hotel (2014)", leading: "1.4 GB", trailing: "1h 39m"),
            artwork: .none,
            aspectRatio: MediaImage.landscape
        )
        .frame(width: 280)
    }
    .padding()
    .background(Color.background)
}

/// The same pair at **AX3**, which is where hand-measured stub heights break: a fixed 19/12pt
/// reserve is only ever right at the default Dynamic Type size, so the accessibility ramp (and
/// tvOS's own ramp) slid the skeleton's text band under the real row's. The stubs take their
/// height from the REAL fonts now, so the two thumbnail bottoms AND the two text bands below them
/// must still line up here. Measure with
/// `render-ruler.py --pt-width 620 --scan-col 0.25,0.75`.
#Preview("SMB skeleton ↔ loaded parity · AX3", traits: .fixedLayout(width: 620, height: 320)) {
    HStack(alignment: .top, spacing: 16) {
        MediaTileSkeleton(aspectRatio: MediaImage.landscape, metadataLines: 2)
            .frame(width: 280)
        MediaTile(
            text: .underArt("The Grand Budapest Hotel (2014)", leading: "1.4 GB", trailing: "1h 39m"),
            artwork: .none,
            aspectRatio: MediaImage.landscape
        )
        .frame(width: 280)
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // Black so the ruler script's run-lengths separate (see `SkeletonParity`).
    .background(.black)
    .environment(\.dynamicTypeSize, .accessibility3)
    .preferredColorScheme(.dark)
}
#endif
