import SwiftUI

// MARK: - Theme-adaptive color helper
//
// One greppable source for the design palette. `Color(light:dark:)` resolves the
// right value for the current appearance through a UIColor trait closure, so call
// sites never branch on colorScheme. Hex is 0xRRGGBB; alpha is separate so the
// handoff's rgba() tints port directly.
extension Color {
    init(light: UInt32, lightAlpha: Double = 1, dark: UInt32, darkAlpha: Double = 1) {
        self = Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            return UIColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

private extension UIColor {
    /// Solid (or alpha-tinted) UIColor from a `0xRRGGBB` literal.
    convenience init(hex: UInt32, alpha: Double = 1) {
        self.init(
            red:   CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue:  CGFloat(hex & 0xFF) / 255,
            alpha: CGFloat(alpha)
        )
    }
}

// MARK: - Color tokens
//
// Named after Apple's semantic vocabulary (label / secondaryLabel / fill /
// separator / background) + app-specific roles (glass, button, chip, selection).
// Dark / Light values: daylight-graphite face (design-system day-theme-lab, 2026-07-18).
// Always reference these qualified — `Color.fill` / `Color.background` / `Color.separator`;
// unqualified `.fill` / `.background` / `.separator` in a modifier resolve to SwiftUI's
// built-in ShapeStyle, not these tokens.
extension Color {
    /// Screen-floor BASE — one FIXED value per appearance, deliberately constant across window
    /// size. Both faces are one hue family (OKLCH H≈285, adopted 2026-07-18, design-system
    /// `day-theme-lab` v4·G): light = "daylight graphite", the night hue lifted to daylight;
    /// dark = the deep blue-gray that tames vibrant poster artwork (true `#000` makes it bloom),
    /// kept just below `surface` so cards still read above it. Floors normally paint
    /// `BackgroundField` (this color is its mid stop); use the base directly only where a flat
    /// color is required.
    ///
    /// We intentionally do NOT use a system background here: `systemBackground` / `secondarySystem…`
    /// lift to a lighter value when the scene is "elevated" (iPad multitasking / scaled window /
    /// modal — Apple's dark-mode depth cue), which reads as the background changing color when you
    /// resize the window. A flat custom color ignores `userInterfaceLevel`, and `screenFloor()`
    /// paints it OVER the system's own lifting content backing — so the floor stays put at every
    /// window size. (Light has no lift to defeat; that's a dark-mode-only mechanism.)
    static let background = Color(light: 0xEBEBF0, dark: 0x16161C)
    static let surface            = Color(light: 0xF8F8FB, lightAlpha: 0.92, dark: 0x1A1A22)  // dark tile opaque, light 0.92 — per handoff

    static let label              = Color(light: 0x1C1C24, dark: 0xFFFFFF)
    // Light alphas tuned to clear WCAG AA against the BINDING backplate (the Color.fill settings
    // pill over the daylight floor, ~#DEDEE4 effective). secondaryLabel carries body/caption text →
    // 4.5:1 (0.78 → 6.72:1 on the pill); tertiaryLabel is the non-text glyph/placeholder tier → 3:1
    // (light 0.60 → 3.97:1, dark 0.45 → 3.60:1). Dark values unchanged (secondary 5.42:1).
    static let secondaryLabel     = Color(light: 0x1C1C24, lightAlpha: 0.78, dark: 0xEBEBF5, darkAlpha: 0.62)
    static let tertiaryLabel      = Color(light: 0x1C1C24, lightAlpha: 0.60, dark: 0xEBEBF5, darkAlpha: 0.45)
    static let separator          = Color(light: 0x1C1C28, lightAlpha: 0.12, dark: 0xFFFFFF, darkAlpha: 0.10)

    static let fill               = Color(light: 0x3C3C4B, lightAlpha: 0.10, dark: 0x787887, darkAlpha: 0.24)
    static let fillSecondary      = Color(light: 0x3C3C4B, lightAlpha: 0.06, dark: 0x787887, darkAlpha: 0.16)

    static let glass              = Color(light: 0xF6F6FA, lightAlpha: 0.52, dark: 0x1C1C22, darkAlpha: 0.52)
    static let glassBorder        = Color(light: 0xFDFDFF, lightAlpha: 0.80, dark: 0xFFFFFF, darkAlpha: 0.14)

    /// Hero/detail circular glass actions (Favorite, Watched, …). Fixed dark frosted
    /// chrome over photography — not theme-adaptive, so bright artwork and the light face
    /// don't wash the control out or flip it to the light-glass variant.
    static let heroGlass          = Color(red: 0.08, green: 0.08, blue: 0.10).opacity(0.62)
    static let heroGlassBorder    = Color.white.opacity(0.28)

    /// Dark "ink" for glyphs/labels on the player's solid-white active surfaces (active
    /// chip, primary play button). Fixed (not theme-adaptive) on purpose, like `heroGlass`:
    /// the player is pinned `.dark` and paints explicit white/ink rather than the adaptive
    /// label tokens, so this stays `#0a0a0c` regardless of appearance. Mirrors the dark
    /// value of `buttonLabel`; kept as its own named token so the
    /// player never depends on an adaptive token resolving dark.
    static let playerInk          = Color(red: 10 / 255, green: 10 / 255, blue: 12 / 255)

    // The player's shades. It is pinned dark over video, so they are fixed like `playerInk`: a paper
    // ancestor can never tint them.
    /// Quieter than white: a line under a title, a time left, a chapter's mark on the bar.
    static let playerSecondary = Color.white.opacity(0.7)
    /// Quieter than ink, on a white control: a chip's second word, a mark on the played bar.
    static let playerInkSecondary = playerInk.opacity(0.6)
    /// A wash or a rim of ink on a white control.
    static let playerInkFill = playerInk.opacity(0.15)
    /// The rim of a chip, a disc, a menu or a card.
    static let playerHairline = Color.white.opacity(0.2)
    /// The rim of the one that is open, picked or focused.
    static let playerHairlineActive = Color.white.opacity(0.5)
    /// The one that is picked: a menu's row, a chip on Apple TV.
    static let playerSelectionFill = Color.white.opacity(0.22)
    /// The box behind small text: a menu's badge, an error's details. Equals `fill`'s dark face.
    static let playerFill = Color(red: 120 / 255, green: 120 / 255, blue: 135 / 255).opacity(0.24)
    /// The part of the bar, or of the loading ring, that is not filled.
    static let playerTrack = Color.white.opacity(0.2)
    /// The part of the bar that has loaded.
    static let playerTrackBuffered = Color.white.opacity(0.36)
    /// Behind a control's clear glass, so its glyph reads over a bright picture.
    static let playerGlassDim = Color.black.opacity(0.3)
    /// Over the whole picture, while the bar or the shelf is what there is to look at.
    static let playerVideoDim = Color.black.opacity(0.5)
    /// Under whatever is drawn straight onto the picture.
    static let playerShadow = Color.black.opacity(0.55)

    // Bright pill in dark mode (white fill / ink label), dark pill in light mode
    // (deep-graphite fill / off-white label) — used everywhere including over hero photography.
    static let buttonFill         = Color(light: 0x22222A, dark: 0xFFFFFF)
    static let buttonLabel        = Color(light: 0xF5F5F8, dark: 0x0A0A0C)
    // The hero/detail Play pill has NO tokens here on purpose: it is theme-FIXED white + `playerInk`
    // in both themes (owner directive 2026-07-14 — it rides artwork and must not flip with the app
    // theme). See PrimaryPlayButton.swift.
    /// Selected-chip glass tint (the library header chips' `.tint` when a genre is
    /// applied). Translucent on purpose: at the old 0.92 the tint was effectively opaque,
    /// so the "glass" chip read as flat paint — and on tvOS a solid white chip is the
    /// system's FOCUSED look, which made selection ambiguous. The native `.glass` style
    /// owns the label color against it.
    ///
    /// Second consumer, different assumption: the search scope chips (`SearchScopeChips`) use it as
    /// a `.glassProminent` tint, and THAT style does NOT own a legible label color against it — it
    /// keeps drawing white whatever the tint is — so that call site paints BOTH its states' labels
    /// explicitly (`buttonLabel` here, `label` on `chipRestFill`, `playerInk` on focus). Retune the
    /// alpha and check both consumers, plus `chipRestFill`, which has to stay clearly quieter.
    static let chipSelectedFill   = Color(light: 0x22222A, lightAlpha: 0.88, dark: 0xFFFFFF, darkAlpha: 0.78)
    /// UNSELECTED scope-chip fill — `chipSelectedFill`'s resting counterpart under the same
    /// `.glassProminent` style (`SearchScopeChips`).
    ///
    /// Deliberately ASYMMETRIC, and not a reuse of `fill`, because the two faces sit on opposite
    /// substrates: prominent glass composites the tint over a near-WHITE backing on the light face,
    /// so a graphite wash at the resting-control alphas is swallowed whole. Render-proven on the
    /// daylight floor (`#EBEBF0`): `selectionFill`'s 0.09 landed the capsule at `#ECECED` (1.01:1 —
    /// invisible) and `fill`'s 0.10 at `#EBEBEC` (1.00:1 — literally the floor). The dark face has
    /// no such backing and reads correctly at 0.15.
    /// - dark `0xFFFFFF @ 0.15` — byte-identical to `selectionFill`'s dark face, which is what the
    ///   chips tinted with before this token existed, so the dark rendering is unchanged by
    ///   construction (verified: the "Search scope chips" snapshot diffs to zero pixels).
    /// - light `0x282837 @ 0.33` — tuned by render (2026-07-27, "Search scope chips · light"
    ///   preview) against the DARK face's approved presence: unselected-fill-vs-floor is 1.78:1
    ///   there, and the 0.14 → 0.28 → 0.38 → 0.33 sweep measured 1.10 / 1.48 / 1.88 / 1.66:1. 0.33
    ///   is the closest step to face parity that still reads as translucent glass rather than the
    ///   flat gray paint 0.38 turned into — and at 1.66:1 against the floor versus the selected
    ///   chip's 9.07:1, "quieter" is unambiguous.
    static let chipRestFill       = Color(light: 0x282837, lightAlpha: 0.33, dark: 0xFFFFFF, darkAlpha: 0.15)
    /// Focus ring behind `FocusableScrollText`'s scrollable body — its ONLY consumer since the
    /// search scope chips moved to `chipRestFill` (their light face needed ~3.5× this alpha to
    /// survive prominent glass; this ring paints straight onto the floor and is tuned for that).
    static let selectionFill      = Color(light: 0x282837, lightAlpha: 0.09, dark: 0xFFFFFF, darkAlpha: 0.15)

    /// Status "active" green — the server LED (`--ok #3DA45A`). The one sanctioned non-mono color
    /// besides destructive red; it marks state, not brand, so the No-Accent rule still holds.
    static let ok                 = Color(light: 0x3DA45A, dark: 0x3DA45A)

    /// Destructive action red — Clear / Remove Server (handoff `--destructive #D8513E`). Warmer
    /// than the system red on purpose — the one deliberate temperature contrast on the cool floors,
    /// which is exactly what a destructive accent wants; the dark face brightens a touch so it
    /// clears contrast on the graphite floor. The sanctioned destructive color across Settings.
    static let destructive        = Color(light: 0xD8513E, dark: 0xE0604D)

    /// The loading/missing artwork field behind every poster and thumbnail. Two-faced so it tracks
    /// the palette: a recessed daylight block by day, a lifted graphite block at night — never a
    /// fixed dark gray (which read as a hole punched in the light floor).
    static let artworkPlaceholder = Color(light: 0xDDDDE4, dark: 0x26262C)
}

// MARK: - Background field
//
// The ambient light-field both screen floors paint (adopted 2026-07-18 with the daylight-
// graphite face): a luminance-only elliptical falloff of the floor's own hue — lighting,
// not decoration; hue gradients stay banned (see DESIGN.md). Geometry matches the
// design-system tokens.css `radial-gradient(120% 90% at 50% 30%)`; stops are ±3–4% L by
// day and a deliberately halved 1.06:1 span at night (dark-adapted eyes amplify deltas).
// The dark inner stop is the launch field's own `#17171E`, so launch → app dissolves.
// Screen-pinned by construction: it's painted per content region, never scrolls with content.
enum BackgroundField {
    /// Lit center of the field, above `Color.background` (the mid stop).
    static let inner = Color(light: 0xF1F1F5, dark: 0x17171E)
    /// Edge falloff of the field, below `Color.background`.
    static let outer = Color(light: 0xE1E1E8, dark: 0x111116)

    /// The floor style. `EllipticalGradient` is both a `ShapeStyle` and a `View`, so this
    /// serves `.background {}`, `.presentationBackground()`, and bare `ZStack` layers alike.
    static var style: EllipticalGradient {
        EllipticalGradient(
            stops: [
                .init(color: inner, location: 0),
                .init(color: .background, location: 0.55),
                .init(color: outer, location: 1),
            ],
            center: UnitPoint(x: 0.5, y: 0.30),
            startRadiusFraction: 0,
            endRadiusFraction: 1.0
        )
    }
}

// MARK: - Metric tokens (radii, spacing)
//
// "native+" call: radii are custom (the concentric system is the brand "feel"
// lever); native List/Form keep their own system insets; typography is native
// Dynamic Type (added per-screen in later phases). Content insets land in P2,
// replacing AppLayout.contentHMargin (kept as one source until then).
enum Radius {
    static let panel: CGFloat = 24    // sidebar, large bars, modals
    static let card: CGFloat = 18     // cards, list groups, info cards
    static let field: CGFloat = 14    // text fields, form buttons
    static let tile: CGFloat = 12     // posters, thumbs, small tiles
    static let chip: CGFloat = 10     // the library-banner type-glyph chip
    static let badge: CGFloat = 7     // 4K/HDR/CC metadata badges (per handoff)
    static let titleLine: CGFloat = 6 // a loading stub standing in for a title line
    static let textLine: CGFloat = 4  // a loading stub standing in for a line of text
    static let flat: CGFloat = 0      // a loading stub that fills a full-bleed band
}

/// The empty and error placeholder (`StatusStateView`). The message wraps at a reading measure
/// instead of running the width of an iPad or a television, and Apple TV's larger type takes
/// larger gaps.
enum StatusState {
    static var messageMaxWidth: CGFloat {
        #if os(tvOS)
        1000
        #else
        520
        #endif
    }
    /// Added to the title's own bottom padding, which the system view sizes for its description.
    static var messageTop: CGFloat {
        #if os(tvOS)
        Space.s3
        #else
        -Space.s12
        #endif
    }
    static var actionTop: CGFloat {
        #if os(tvOS)
        Space.s30
        #else
        Space.s18
        #endif
    }
}

/// Hero / detail action row (Play pill + circle buttons). The pill height and circle diameter
/// are matched so the row aligns (iPhone 50 / iPad 52 / Apple TV 76). The tv height is taller
/// than a strict scale-up: the tv `.headline` resolves to ~38pt, and the earlier 62pt height
/// held that label at ratio 1.6 vs iPad's 3.1 — visibly squashed. 76 (ratio 2.0) matches
/// native tvOS button proportions around a 38pt label without ballooning the row.
enum ActionRow {
    static func controlHeight(_ idiom: AppIdiom) -> CGFloat {
        #if os(tvOS)
        76
        #else
        idiom == .regular ? 52 : 50
        #endif
    }
    static let gap: CGFloat = Space.s16
    /// Glyph font inside the circle buttons (Favorite, Watched, pager chevron). iOS keeps the
    /// Play pill's `.headline` (17pt in the 50/52pt disc) so the row's optical weight matches.
    /// tvOS pins an explicit size instead: its `.headline` resolves to 38pt (HIG tv ramp), which
    /// overfills the disc — glyph/disc 0.61 vs iOS's 0.34. 30pt (~0.39 in the 76pt disc) keeps
    /// the same 10-ft legibility boost over strict proportionality (would be ~26pt) the old
    /// 26-in-62 (0.42) carried, without the crowded look.
    static var glyphFont: Font {
        #if os(tvOS)
        .system(size: 30, weight: .semibold)
        #else
        .headline.weight(.semibold)
        #endif
    }
}

/// Continue Watching / Next Up horizontal shelves (2:3 poster tiles).
enum HomeShelf {
    static let tileWidth: CGFloat = 172
    /// Jellyfin thumb width for @3x at `tileWidth` (avoids soft upscaling).
    static let imageMaxWidth: Int = 520
    /// Height the frosted blur feathers up from the caption into the poster (TV-style).
    static let footerBlurFeatherBleed: CGFloat = 56
    /// The bar-only feather (a caption-less footer — the series season rows, whose caption moved to
    /// the metadata row below). A lone 5pt progress bar needs far less ramp than a caption band, and
    /// the full 56pt bleed reads as a heavy smear over a short 16:9 episode tile — so feather ~half.
    static let footerBarOnlyFeatherBleed: CGFloat = 24
    /// Darkening under the caption for text legibility on bright artwork.
    static let footerScrimOpacity: Double = 0.55
    /// Caption/progress insets inside the frosted footer — shared by `MediaTile` and the
    /// `GlassSurface` preview tile so the two can't drift apart. Horizontal inset equals
    /// `Radius.tile`: the caption and the bar share ONE left edge (a bar-only extra inset
    /// mis-aligned them, device-caught), and at the radius line the bar's ends clear the
    /// corner curvature the tvOS focus lift magnifies. One value serves both constraints.
    static let footerCaptionInsetX: CGFloat = 12
    static let footerCaptionInsetBottom: CGFloat = 7
}

/// Series detail episode shelves (16:9 landscape — matches Jellyfin episode primary).
enum SeriesShelf {
    static let episodeTileWidth: CGFloat = 240
    /// Jellyfin thumb width for @3x at `episodeTileWidth` (avoids soft upscaling).
    static let imageMaxWidth: Int = 720
}

enum Space {
    static let s3: CGFloat = 3
    static let s8: CGFloat = 8
    static let s12: CGFloat = 12
    static let s14: CGFloat = 14
    static let s16: CGFloat = 16
    static let s18: CGFloat = 18
    static let s22: CGFloat = 22
    static let s26: CGFloat = 26
    static let s30: CGFloat = 30
    static let s40: CGFloat = 40
    static let s60: CGFloat = 60
}

extension View {
    /// A read-only label on a soft capsule: status pills, progress notes. The font
    /// and color stay with the role; this is the shape, fill and padding.
    func capsuleLabel() -> some View {
        #if os(tvOS)
        let padding = (h: Space.s18, v: Space.s12)
        #else
        let padding = (h: Space.s12, v: Space.s8)
        #endif
        return self
            .padding(.horizontal, padding.h)
            .padding(.vertical, padding.v)
            .background(Color.fill, in: Capsule(style: .continuous))
    }
}

extension Animation {
    /// The house "organic settle" spring for user-initiated reveals and snaps (hero carousel
    /// page settle, detail overview expand). One token so the settle feel can't drift between
    /// surfaces; call sites keep their own Reduce-Motion gating.
    static let organicSettle = Animation.spring(response: 0.4, dampingFraction: 0.86)

    /// Button-style press-dim: fade a label's opacity down while pressed, back up on release.
    /// Shared by the tvOS chip/quiet button styles and the iOS flat form CTA — three separate
    /// `ButtonStyle`s doing the identical "dim on `isPressed`" cue, so the feel can't drift
    /// between them.
    static let pressDim = Animation.easeOut(duration: 0.12)

    /// Artwork fade-in over its BlurHash/gray placeholder after a real network or disk load
    /// (`ArtworkFadeIn`). Memory-cache hits skip this entirely — see that file.
    static let artworkReveal = Animation.easeOut(duration: 0.25)

    /// Screen-level loading→loaded/failed/empty content crossfade (`CrossfadeStateSwap`),
    /// iOS/iPadOS only — tvOS keeps its pre-existing hard cut (re-identifying focusable
    /// content mid-animation strands the focus engine).
    static let contentSwap = Animation.easeOut(duration: 0.25)

    /// iOS touch-down press response for full-bleed artwork tiles (`PressableTileStyle`): a
    /// subtle press-in scale + opacity, before the `.zoom` detail push fires.
    static let tilePressResponse = Animation.easeOut(duration: 0.15)

    /// The tile springing back when the finger lifts.
    static let tilePressRelease = Animation.spring(response: 0.3, dampingFraction: 0.75)

    /// tvOS player HUD chrome opacity toggle (full controls layer, `.fullHUD` vs floor/scrub) — fast
    /// and retargetable, so a rapid re-tap or Menu-press mid-reveal reverses instantly instead
    /// of replaying the whole curve from zero.
    static let chromeToggle = Animation.easeOut(duration: 0.15)

    /// The system's fade when the status bar hides or shows, measured off the simulator: SwiftUI
    /// hands the status bar no transaction, so its timing is the system's and the app can only
    /// match it. The touch player's chrome shows and hides on it, so the top bar and the status
    /// bar above it move as one.
    static let statusBarFade = Animation.easeInOut(duration: 0.3)

    /// Player HUD/transport sub-element crossfade — the shared pace for the controls' own
    /// scrim/transport swaps (drag-scrub scrim, stall ring, centre transport) and the floor's
    /// content-state flags (scrubbing, playing, stall) that drive them. One token so this
    /// interlocking state machine can't drift between the two files that implement it.
    static let playerStateCrossfade = Animation.easeInOut(duration: 0.2)

    /// Full-screen player cover crossfade — the reload spinner and the track-switch failure
    /// overlay, both full-bleed covers gated on a flag over the live floor.
    static let playerCoverFade = Animation.easeInOut(duration: 0.3)
}
