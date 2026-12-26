import SwiftUI

/// Shared hero geometry so the Home `HomeHeroCarousel` and the detail headers can't
/// drift apart. A plain namespace (not a static on the generic `HeroBand`, which would
/// force callers to spell out its two type parameters just to read a constant).
enum HeroMetrics {
    /// Readable column width for hero foreground content (title, meta, actions). tv widens with
    /// its type ramp — 720 on the 1920pt canvas was the iPad column verbatim (the audit's C1/C3
    /// "tv sized like iPad" defect class, which missed the hero).
    static func contentMaxWidth(idiom: AppIdiom) -> CGFloat {
        idiom == .tv ? 1080 : 720
    }
    /// The buttons in the hero's row on Apple TV, as tall as the system's own at that size.
    static let tvActionHeight: CGFloat = 94
    /// Overview blurb — tighter on iPad so three lines wrap sooner. tv holds iPad's ~32em measure
    /// at the tvOS subheadline size (≈29pt vs 15pt): 480 × 29/15 ≈ 880.
    static func overviewMaxWidth(idiom: AppIdiom) -> CGFloat {
        switch idiom {
        case .compact: contentMaxWidth(idiom: .compact)
        case .regular: 480
        case .tv: 880
        }
    }
    /// Band aspect ratio (width ÷ height): 2:3 poster on iPhone, 16:9 landscape on iPad.
    nonisolated static func bandAspectRatio(regularWidth: Bool) -> CGFloat {
        regularWidth ? MediaImage.landscape : MediaImage.poster
    }
    /// The band's resting height for a given width — the SAME number `heroBandFrame`'s aspect ratio
    /// produces for the in-scroll spacer. One formula so the fixed backdrop and the spacer that
    /// reserves room for it can never disagree by a point.
    nonisolated static func bandHeight(forWidth width: CGFloat, regularWidth: Bool) -> CGFloat {
        width / bandAspectRatio(regularWidth: regularWidth)
    }
    /// How far the band's top sits below the scroll view's top, down to where the whole band has
    /// scrolled off. `nonisolated`: called from the scroll view's `@Sendable` geometry closure.
    nonisolated static func scrollAdjustment(contentOffset: CGFloat, bandHeight: CGFloat) -> CGFloat {
        max(-contentOffset, -bandHeight)
    }
    /// Half-speed parallax lag for a signed scroll adjustment (positive = pull-down
    /// rubber-band, negative = scrolled into the feed). Only the scrolled-down side
    /// shifts — pull-down belongs to the stretch zoom. The artwork rides at half the
    /// content's speed, the Apple-TV-style hero lag.
    static func parallaxShift(forScrollAdjustment value: CGFloat) -> CGFloat {
        max(0, -value) * 0.5
    }
    /// Stretch-zoom scale for a pull-down rubber-band: the picture grows to fill the gap the
    /// rubber-band opened. Only the positive side scales — the scrolled-down side belongs to
    /// `parallaxShift`; the two effects are mutually exclusive by sign.
    /// `nonisolated`: pure math, also called from tvOS's `@Sendable` render closure.
    nonisolated static func stretchScale(forScrollAdjustment value: CGFloat, bandHeight: CGFloat) -> CGFloat {
        guard bandHeight > 0 else { return 1 }
        return 1 + max(0, value) / bandHeight
    }
    /// tvOS hero height as a fraction of the viewport — the FALLBACK for the first layout pass only.
    /// The band normally fills the true PHYSICAL screen via the measured `\.heroViewportHeight` (see
    /// `HeroBandFrame` + `heroScreenSafeArea`), because `containerRelativeFrame` on its own is
    /// safe-area-bounded and lands an overscan strip short — that shortfall peeked the next row and
    /// read as a hero shifted up off a gap. 1.0 keeps the one-frame fallback as close to the final
    /// full-screen height as possible (minimal settle), and at full height the 16:9 landscape artwork
    /// fills a 16:9 TV edge-to-edge with no vertical crop. Deliberately NOT width-derived: a
    /// width-derived band grows taller when the `.sidebarAdaptable` menu collapses, shoving the
    /// bottom-anchored controls down and scrolling the band's top off-screen; a constant value holds.
    static let tvHeroHeightFraction: CGFloat = 1.0
    /// On tvOS the full-bleed hero fills the whole viewport, so its bottom-anchored controls must
    /// sit well ABOVE the bottom — not merely past the overscan margin, but far enough that the
    /// focus engine doesn't auto-scroll the whole hero to lift the focused Play/Favorite into the
    /// title-safe zone and reveal "look-ahead" context below them (a control near the bottom edge
    /// makes tvOS scroll the band up, dragging the next shelf in and breaking the full-screen
    /// look). The 180pt was tuned against that observed focus behavior on device — an ABSOLUTE,
    /// deliberately not derived from `tvOverscanInset` (a horizontal gutter token whose value
    /// tracks the system inset and can move; this calibration must not move with it). Parks the
    /// controls in the lower third where Apple's own TV hero sits. iPhone/iPad have no overscan,
    /// so they keep the tight inset.
    static func foregroundBottomInset(idiom: AppIdiom) -> CGFloat {
        switch idiom {
        // tvOS parks the controls well above the overscan.
        case .compact: Space.s40
        case .regular: Space.s30
        case .tv: 180
        }
    }
    /// Extra lift for a foreground that has page dots under it. On compact the dots sit directly
    /// below the action row; without the lift they are 10pt from it and 24pt from the band's edge.
    static func pagedForegroundLift(idiom: AppIdiom) -> CGFloat {
        idiom == .compact ? Space.s8 : 0
    }

    /// Bottom inset for the carousel's page dots, measured from the band's bottom edge. compact/regular
    /// tuck them just below the action row (the old iPhone `Space.s3` jammed them against the poster's
    /// bottom seam, reading as "falling out" of the hero into the shelves). tvOS keeps them near the
    /// bottom edge — just clear of the title-safe line — NOT lifted with the controls: the dots
    /// aren't focusable, so they don't trigger the focus-scroll the controls' inset guards against, and a
    /// page indicator reads better at the bottom than floating in the lower third. Absolute for the
    /// same reason as `foregroundBottomInset`: a VERTICAL calibration must not ride the horizontal
    /// `tvOverscanInset` token (it happened to share the old 90 value).
    static func pageIndicatorBottomInset(idiom: AppIdiom) -> CGFloat {
        switch idiom {
        case .compact, .regular: Space.s22
        case .tv: 90
        }
    }
    /// Height of the page's contact shadow on the artwork (`HeroEdgeShadow`). Short on purpose —
    /// occlusion shadows hug their edge; anything taller reads as a scrim, which is the legibility
    /// veils' job. tv scales with the rest of the chrome.
    static func edgeShadowHeight(idiom: AppIdiom) -> CGFloat {
        idiom == .tv ? 34 : 22
    }
    /// The per-side horizontal overscan (pt) — the smallest seam-free value, owner-tuned on
    /// device with a live slider against the worst real backdrop (2026-08-10: 2pt only weakened
    /// the line, 3.5 is the floor). Don't shave it further without re-running that tuning.
    static let edgeOverscanPoints: CGFloat = 3.5
    /// Overscan of the picture INSIDE the extension effect, as a UNIFORM scale:
    /// `edgeOverscanPoints` out-paints the band on each side, the vertical trim follows at the
    /// aspect's proportion (aspect preserved — an x-only scale distorted). The effect clips the
    /// overhang, leaving the boundary column interior pixels instead of somebody's antialiased
    /// edge — see the overscan note in `HeroBackdropPicture`.
    static func edgeOverscanScale(bandWidth: CGFloat) -> CGFloat {
        guard bandWidth > 0 else { return 1 }
        return 1 + edgeOverscanPoints * 2 / bandWidth
    }
    /// Clearance between the band's bottom edge and the detail page's first text line (the open
    /// ledger). Deliberately wider than a plain section gap: the floor bleed carries the artwork's
    /// color down onto the page here, so text sitting a section-gap away read as pinned to the
    /// artwork — the extra air lets the spill breathe before type starts. One token for BOTH
    /// detail screens (movie shipped 18pt, series 22pt — they had already drifted).
    static func floorTextClearance(idiom: AppIdiom) -> CGFloat {
        switch idiom {
        case .compact: 30
        case .regular: 34
        case .tv: 48
        }
    }
    /// How far the floor bleed (`HeroFloorBleed`) spills below the band's bottom edge. Absolute pt,
    /// not band-derived: the spill belongs to the PAGE under the band (roughly one shelf-header's
    /// worth of ambience), so it shouldn't grow with a taller poster band.
    static func floorBleedHeight(idiom: AppIdiom) -> CGFloat {
        switch idiom {
        case .compact: 170
        case .regular: 210
        case .tv: 240
        }
    }
    static func foregroundHorizontalInset(idiom: AppIdiom) -> CGFloat {
        switch idiom {
        // The hero column and the shelves under it share one leading edge.
        case .compact, .regular: AppLayout.contentHMargin(idiom: idiom)
        // The hero artwork is full-bleed on tvOS (`heroScreenSafeArea()` drops the horizontal
        // safe area), so the foreground needs the overscan inset back in ABSOLUTE terms — it
        // isn't under the `tvContentInset()` wrapper that re-insets the shelves/body. This keeps
        // the title/Play column aligned with the shelves at `overscan + contentHMargin`.
        case .tv: AppLayout.tvOverscanInset + AppLayout.contentHMargin(idiom: .tv)
        }
    }
    /// Caps the hero foreground column so the title + actions never climb arbitrarily high up the
    /// band; the overview blurb flexes its line count to fill whatever height is left under that cap
    /// (see `AdaptiveHeroOverview`). A constant per idiom, not band-derived — the cap is the point.
    static func foregroundMaxHeight(idiom: AppIdiom) -> CGFloat {
        switch idiom {
        case .compact: 300
        case .regular: 340
        case .tv: 460
        }
    }
    /// Logo box height per idiom. The wordmark replaces the text title, so it keeps the title's
    /// established ~1.85× visual mass (60/32, 96/52) at each idiom's scale — tv = 76pt × 1.85.
    static func logoHeight(idiom: AppIdiom) -> CGFloat {
        switch idiom {
        case .compact: 60
        case .regular: 96
        case .tv: 140
        }
    }

    /// Width cap for the TRIMMED logo — deliberately tighter than the column
    /// (`contentMaxWidth`, the old cap): with the alpha margins cropped away
    /// (`LogoAlphaTrim`), an ultra-wide wordmark would otherwise span the whole readable
    /// column and dwarf its neighbors. Height × this cap is the box every mark aspect-fits
    /// into, which is what keeps different logos at a SIMILAR visual size.
    static func logoMaxWidth(idiom: AppIdiom) -> CGFloat {
        switch idiom {
        case .compact: 300
        case .regular: 440
        case .tv: 640
        }
    }

    /// How long Home's hero shows a title before the next one.
    static let pageSeconds: TimeInterval = 6
    /// A hero counts as on screen while this much of it shows.
    static let visibleSliver = 0.01
    /// Scrolled up past this, the content under the hero is what is being looked at.
    static let scrollSlop: CGFloat = 8
    /// How far up an iPhone's hero its frosted fade rises, against its height.
    static let bottomFadeCoverage: CGFloat = 0.66
    /// Further than anything a clip leaves open can reach.
    static let openSide: CGFloat = 10_000
}

/// The artwork's light on the page under a hero (`HeroFloorBleed`): a mesh of the item's BlurHash
/// whose colors drift sideways.
enum FloorBleed {
    /// The finer the grid, the smoother a color travels. Five rows also carry the fade.
    static let columns = 5
    static let rows = 5
    static let framesPerSecond = 20.0
    /// The part of the picture it reflects, from the bottom edge up, so the colors meet the artwork's.
    static let sampledTop: Float = 0.6
    /// (1 − t)² down the rows, strong at the artwork's edge with a long tail, and under full strength
    /// so shelf titles stay readable over it: it is lighting, not a second picture.
    static let rowAlphas = [1.0, 0.56, 0.25, 0.06, 0.0].map { $0 * 0.7 }

    /// How far each row's window onto the picture has slid sideways. This is the motion one sees:
    /// moving the mesh's points alone never showed over a stretch of even color.
    ///
    /// The row at the artwork's edge drifts least and the last one most. The periods never line up
    /// with each other or with `points`, so it does not visibly loop. Nil (Reduce Motion) is at rest.
    static func rowDrifts(at t: TimeInterval?) -> [Float] {
        guard let t else { return Array(repeating: 0, count: rows) }
        let d0 = Float(0.08 * sin(2 * Double.pi * t / 19))
        let d2 = Float(0.17 * sin(2 * Double.pi * t / 13 + 2.1))
        let d4 = Float(0.26 * sin(2 * Double.pi * t / 23 + 4.4))
        return [d0, (d0 + d2) * 0.5, d2, (d2 + d4) * 0.5, d4]
    }

    /// The mesh itself, a texture under that drift: a slow wave travels along the middle row, a
    /// weaker one runs against it, and both swell and settle over half a minute. The outer points
    /// stay on the edges, so the mesh always fills its box. Nil (Reduce Motion) is the flat grid.
    static func points(at t: TimeInterval?) -> [SIMD2<Float>] {
        (0..<rows).flatMap { row in
            (0..<columns).map { column in
                let u = Float(column) / Float(columns - 1)
                let v = Float(row) / Float(rows - 1)
                guard let t, row == rows / 2 else { return SIMD2(u, v) }
                let travel = 2 * Double.pi * (t / 14) - Double(u) * (2 * .pi * 0.75)
                let counter = 2 * Double.pi * (t / 9) + Double(u) * (2 * .pi * 0.5)
                let envelope = 0.7 + 0.3 * sin(2 * Double.pi * t / 31)
                let isInterior = column != 0 && column != columns - 1
                return SIMD2(
                    u + (isInterior ? Float(0.025 * sin(travel + 1.1) * envelope) : 0),
                    v + Float((0.10 * sin(travel) + 0.04 * sin(counter)) * envelope)
                )
            }
        }
    }
}
