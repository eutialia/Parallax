import SwiftUI
import ParallaxFeatures

extension EnvironmentValues {
    /// Whether the Home tab is currently the selected tab. Set on the Home tab's root so
    /// off-tab `HeroPageIndicator` timers and `HeroFloorBleed` timelines pause when the user
    /// switches to Search, Favorites, Libraries, or Settings; defaults `true` elsewhere so
    /// pushed detail screens in other tabs keep animating normally.
    @Entry var isHomeTabActive: Bool = true
}

// Hero legibility — what keeps the white title/actions readable over artwork we don't control.
// Idiom-split by STRUCTURE, not taste (owner-settled 2026-08-10): a band-level treatment only
// reads as UI when its geometry matches a UI structure. On the tall iPhone band the text column
// spans the full width, so a full-width frosted bottom fade (`HeroBottomFade`) reads as the
// column's own backing — it stays. On the wide landscape band (iPad/tvOS) the foreground is a
// bottom-leading corner column: a full-width band washed acres of empty artwork, and the
// corner-focused ellipse (`HeroCornerFade`, deleted) mapped to no visible structure and read as a
// smudge on the photo — so the wide band carries NO veil at all; the type protects itself with
// the tight per-glyph contours below (`heroTypeContour`/`heroLogoContour`). A WIDE SOFT HALO on
// the whole column was tried first and killed the same day — a halo reads as a layer, a contour
// reads as part of the letterform; keep that distinction when tuning. `HeroEdgeShadow` is not a
// veil — it's the band boundary's depth cue and stays on every idiom.
//
// On iPhone/iPad the treatments ride ABOVE the `backgroundExtensionEffect` (the veil in
// `HeroBackdropPicture` extends their frame under a side bar); tvOS composites them with the artwork.

/// Frosted bottom fade — the compact (iPhone) legibility. A full-width band-level layer: fills the
/// band, then frosts + scrims the bottom `HeroMetrics.bottomFadeCoverage` of it (progressive `.ultraThinMaterial` ramp
/// + dark scrim, pinned dark), so the title/actions seated at the bottom stay legible over any
/// artwork. The fraction is measured off the band, so it scales across device sizes.
struct HeroBottomFade: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: proxy.size.height * HeroMetrics.bottomFadeCoverage)
                .shelfTileFooterGlass()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Type contour (wide screens)

extension View {
    /// Contour for hero TYPE over the bare wide-band artwork (owner-requested 2026-08-10):
    /// a tight dark shadow hugging the glyph edges, not the big soft halo (that variant was
    /// tried on the whole column and killed the same day; a wide halo reads as a layer, a
    /// contour reads as part of the letterform). Compact is a no-op: the iPhone band keeps
    /// its bottom fade and its signed-off look.
    @ViewBuilder
    func heroTypeContour(idiom: AppIdiom) -> some View {
        if idiom == .compact {
            self
        } else {
            dropShadow(.typeContour)
        }
    }

    /// The LOGO variant: same idea, softer and larger — a wordmark PNG is a big shape, and the
    /// 1.5pt text contour under it reads as a rendering artifact. SwiftUI's `shadow` follows the
    /// view's alpha, so the trimmed transparent PNG casts a letter-shaped plate, not a box.
    /// Compact no-op for the same reason as `heroTypeContour`.
    @ViewBuilder
    func heroLogoContour(idiom: AppIdiom) -> some View {
        if idiom == .compact {
            self
        } else {
            dropShadow(.logoContour)
        }
    }
}

/// The edge-depth cue — the band boundary read as ELEVATION, not decoration (owner-directed
/// 2026-07-18, after the colored "picture rail" flopped): the page below the band is a surface
/// standing IN FRONT of the artwork's plane, supporting it, and ALL of the depth is drawn on the
/// artwork's side — this contact shadow, cast by the page up onto the recessed artwork. The page
/// itself stays a seamless whole (a 1pt specular "lip" on its top edge shipped briefly and read as
/// a stray white line by day — owner-killed; no chrome on the page side, ever). The floor bleed
/// then reads as the artwork's light washing down onto that surface — one coherent physical story.
///
/// A short darkening ramp hugging the band's bottom edge, tight and soft like a real occlusion
/// shadow (not a scrim — legibility belongs to the compact fade / the type contours). On
/// iPhone/iPad it rides `HeroVeilTreatments` ABOVE the extension effect (never mirrored; its
/// frame reaches under a side bar so the mirror darkens in lockstep); tvOS
/// composites it with the artwork. The darkened strip doubles as extra backing for the page
/// dots seated on the edge. Bottom-aligned by the treatments' `.bottomLeading` ZStack; the
/// caller sets the height (`edgeShadowHeight`).
struct HeroEdgeShadow: View {
    var body: some View {
        LinearGradient(gradient: .heroEdgeShadow, startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
    }
}

/// Floor bleed — the artwork's light spilling PAST the band's bottom edge onto the page, instead of
/// any treatment on the artwork itself. Third design of the band-bottom transition, and the keeper
/// (owner directive 2026-07-18): v1 painted floor color over the artwork (frost kept running under
/// the paint + the flat token never matched the field's local tone → visible haze and a step); v2
/// alpha-masked the artwork into the floor (seam solved, but it washed out the page dots that sit on
/// the band's bottom edge). This version leaves the artwork's edge fully intact — dots included —
/// and paints the CONTINUATION below it: a LIVING `MeshGradient` seeded from the item's BlurHash —
/// the mesh colours are the hash's own cosine field sampled bottom-up (mirrored, so the artwork's
/// bottom colours sit at the spill's top, colour-continuous across the edge). The life is COLOUR
/// TRAVEL, not geometry: each mesh row re-samples the field per tick through a slowly drifting
/// window (`FloorBleed.rowDrifts` — the LED-strip model), so the artwork's features themselves wander along
/// the strip, with a residual point wave (`FloorBleed.points`) as texture underneath. No raster involved —
/// the colours come straight from the decoded coefficients, and the mesh interpolates on the GPU.
///
/// Sized and placed by `HeroBand` (an overlay hung below the band's bounds, so later scroll
/// siblings — shelf titles, tiles, the detail ledger — draw over it and it reads as ambience behind
/// the page, not a layer on it). `nil`/malformed hash = no bleed: the clean hard edge ships as-is.
/// Reduce Motion pins the mesh to its resting grid — the spill stays, the breathing stops.
struct HeroFloorBleed: View {
    let hash: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isHomeTabActive) private var isHomeTabActive
    @Environment(PlaybackPresenter.self) private var playback: PlaybackPresenter?
    /// Scroll-viewport visibility (the bleed lives inside the hero's scroll content). Drives the
    /// timeline's `paused:` so the 20 fps mesh work stops once the hero is scrolled out of the
    /// feed or covered by the full-screen player. Starts `true`: `onScrollVisibilityChange`
    /// fires on appearance, and a bleed born off-screen gets paused by that first callback.
    @State private var isVisibleInScroll = true

    private var isPaused: Bool {
        reduceMotion || !isVisibleInScroll || !isHomeTabActive || (playback?.isPlayerCoveringScreen ?? false)
    }

    var body: some View {
        ZStack {
            // The hash is PARSED outside the timeline (base83 decode, once per hash); per tick we
            // re-SAMPLE its cosine field — microseconds — with each row's window drifted sideways.
            if let hash, let meshField = BlurHashDecoder.meshField(from: hash) {
                TimelineView(
                    .animation(minimumInterval: 1 / FloorBleed.framesPerSecond, paused: isPaused)
                ) { context in
                    let t: TimeInterval? =
                        reduceMotion ? nil : context.date.timeIntervalSinceReferenceDate
                    MeshGradient(
                        width: FloorBleed.columns, height: FloorBleed.rows,
                        points: FloorBleed.points(at: t),
                        colors: meshField.colors(
                            columns: FloorBleed.columns, rows: FloorBleed.rows,
                            yStart: 1, yEnd: FloorBleed.sampledTop,
                            rowXOffsets: FloorBleed.rowDrifts(at: t),
                            rowAlphas: FloorBleed.rowAlphas
                        )
                    )
                }
                // Identity = the hash: a carousel page change swaps the bleed with a crossfade,
                // echoing the artwork's own `CrossfadeArtwork` behaviour above it.
                .id(hash)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .organicSettle, value: hash)
        // Any sliver visible keeps the sea alive; pause only once the strip is fully gone.
        .onScrollVisibilityChange(threshold: HeroMetrics.visibleSliver) { isVisibleInScroll = $0 }
        .allowsHitTesting(false)
    }
}
