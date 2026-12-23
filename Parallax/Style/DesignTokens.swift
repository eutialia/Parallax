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

    static let glassBorder        = Color(light: 0xFDFDFF, lightAlpha: 0.80, dark: 0xFFFFFF, darkAlpha: 0.14)

    /// Type, marks and rings drawn on artwork or on the video.
    static let onArt              = Color.white
    /// The solid face of a control that has focus or is active, and of Play. `playerInk` goes on it.
    static let platter            = Color.white
    /// Around a picture that does not fill the screen.
    static let videoFloor         = Color.black
    /// What a mask keeps. Only its opacity counts.
    static let maskOpaque         = Color.black

    /// Behind a button, a badge or a mark drawn on artwork. Fixed dark, not theme-adaptive, so
    /// bright artwork and the light face don't wash it out or flip it to the light-glass variant.
    static let onArtFill          = Color(red: 0.08, green: 0.08, blue: 0.10).opacity(0.62)
    /// The rim around `onArtFill`.
    static let onArtBorder        = Color.white.opacity(0.28)
    /// The part of a tile's progress bar that is not filled.
    static let onArtTrack         = Color.white.opacity(0.28)
    /// The dot of a page that is not the current one.
    static let onArtDot           = Color.white.opacity(0.45)
    /// The oversized glyph on a card with no artwork, quiet enough not to read as loading.
    static let watermark          = label.opacity(0.07)
    /// Over a whole screen, under what has come up on top of it.
    static let screenDim          = Color.black.opacity(0.5)

    /// Dark "ink" for glyphs/labels on the player's solid-white active surfaces (active
    /// chip, primary play button). Fixed (not theme-adaptive) on purpose, like `onArtFill`:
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
    /// The most a seek's pulse darkens the played bar.
    static let playerInkPulse = playerInk.opacity(0.44)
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
    /// Over the player while there is nothing to watch: a film starting, or one that failed.
    static let playerScrim = playerInk.opacity(0.34)
    /// Over a picture that is only waiting or paused, which stays the subject.
    static let playerScrimOverPicture = playerInk.opacity(0.23)
    /// Under whatever is drawn straight onto the picture.
    static let playerShadow = Color.black.opacity(0.55)

    // The scrub's light, on the artwork's accent.
    /// Inside the hollow handle that marks where a seek would land.
    var scrubGhostFill: Color { opacity(0.22) }
    /// Around it.
    var scrubGhostRim: Color { opacity(0.9) }
    /// The most a seek's pulse lights the unplayed bar.
    var scrubPulse: Color { opacity(0.3) }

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

/// The system's own ink, for a tvOS list row and the iPad sidebar: it turns dark on the white
/// platter a focused row wears, which a fixed color can't.
extension ShapeStyle where Self == HierarchicalShapeStyle {
    static var systemLabel: Self { .primary }
    static var systemSecondaryLabel: Self { .secondary }
    static var systemTertiaryLabel: Self { .tertiary }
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

// MARK: - Materials

extension ShapeStyle where Self == Material {
    /// Behind a caption on artwork.
    static var tileFooter: Material { .ultraThinMaterial }
}

// MARK: - Gradients
//
// `footerFrost` and `overviewFade` are masks: only their opacity counts.
extension Gradient {
    /// The artwork's bottom edge darkening where the page stands in front of it.
    static let heroEdgeShadow = Gradient(stops: [
        .init(color: .clear, location: 0),
        .init(color: .black.opacity(0.04), location: 0.45),
        .init(color: .black.opacity(0.10), location: 0.8),
        .init(color: .black.opacity(0.19), location: 1),
    ])
    /// How strongly a tile's footer is frosted: clear past the midpoint, full under the caption.
    static let footerFrost = Gradient(stops: HomeShelf.footerFrostRamp.map {
        .init(color: .black.opacity($0.strength), location: $0.location)
    })
    /// The darkening over that frost, for a caption on bright artwork.
    static let footerScrim = Gradient(colors: [.clear, .black.opacity(0.55)])
    /// A clamped overview's last line fading, so it reads as going on.
    static let overviewFade = Gradient(stops: [
        .init(color: .black, location: 0),
        .init(color: .black, location: 0.72),
        .init(color: .black.opacity(0.35), location: 1),
    ])
    /// Behind the player's controls: darkest under the title and the bar.
    static let playerControls = Gradient(stops: [
        .init(color: .black.opacity(0.62), location: 0),
        .init(color: .black.opacity(0.26), location: 0.24),
        .init(color: .black.opacity(0.26), location: 0.5),
        .init(color: .black.opacity(0.52), location: 0.72),
        .init(color: .black.opacity(0.8), location: 1),
    ])
    /// The side of the picture a double-tap seeks toward, from its outer edge inward.
    static let seekDome = Gradient(stops: [
        .init(color: .playerInk.opacity(0.52), location: 0),
        .init(color: .playerInk.opacity(0.24), location: 0.44),
        .init(color: .clear, location: 0.66),
    ])
    /// The light running along a scrub, a long tail into a bright head. A scrub back is dimmer.
    static func scrubComet(_ accent: Color, forward: Bool) -> Gradient {
        let head = forward ? 0.62 : 0.45
        return Gradient(stops: [
            .init(color: accent.opacity(0), location: 0),
            .init(color: accent.opacity(head * 0.28), location: 0.52),
            .init(color: accent.opacity(head), location: 0.88),
            .init(color: accent.opacity(0), location: 1),
        ])
    }
    /// The flare under the bar's handle as a seek lands.
    static func scrubBloom(_ accent: Color) -> Gradient {
        Gradient(stops: [
            .init(color: accent.opacity(0.85), location: 0),
            .init(color: accent.opacity(0.35), location: 0.45),
            .init(color: accent.opacity(0), location: 1),
        ])
    }
    /// The light crossing a loading placeholder.
    static let skeletonSweep = Gradient(colors: [.clear, .white.opacity(0.28), .clear])
    /// The dark band crossing the player's loading caption.
    static let captionSweep = Gradient(stops: [
        .init(color: .clear, location: 0.2),
        .init(color: .black.opacity(0.55), location: 0.5),
        .init(color: .clear, location: 0.8),
    ])
    /// The room around the sample subtitle in Settings, darker away from it.
    static let stageDim = Gradient(colors: [.black.opacity(0.10), .black.opacity(0.40), .black.opacity(0.58)])
    /// The light on that sample.
    static let stageBeam = Gradient(colors: [.white.opacity(0.10), .clear])
    /// The pool the light leaves under it, falling off as a Gaussian.
    static let stageFloor = Gradient(stops: [
        .init(color: .white.opacity(0.095), location: 0),
        .init(color: .white.opacity(0.075), location: 0.35),
        .init(color: .white.opacity(0.038), location: 0.62),
        .init(color: .white.opacity(0.010), location: 0.84),
        .init(color: .clear, location: 1),
    ])
}

// MARK: - Dimming

/// How much of a view is left when it fades back without leaving.
enum Dim {
    /// On screen but not to be used now: disabled, unavailable, behind an open shelf, being refreshed.
    static let inactive = 0.4
    /// Under a press.
    static let pressed = 0.85
    /// A seek's chevron between two pulses.
    static let chevron = 0.2
    /// The stretch a drag has opened on the bar, quieter than the pulse of a seek under way.
    static let scrubGap = 0.6
    /// Not seen, but there: a fully clear field can refuse the keyboard.
    static let unseen = 0.02
}

// MARK: - Scale

/// How large a view is drawn against its own size.
enum Scale {
    /// A tile under a finger.
    static let pressed: CGFloat = 0.97
    /// What has focus on Apple TV.
    static let focusLift: CGFloat = 1.06
    /// Where something that grows into place starts: the paused glyph, a seek's chevron.
    static let entering: CGFloat = 0.85
    /// A circle reads smaller than the pill it stands beside at the same height.
    static let discBesidePill: CGFloat = 1.05
    /// A light drawn mark, like Jellyfin's, reads smaller than a solid symbol of the same size.
    static let templateGlyph: CGFloat = 1.1
}

extension Angle {
    /// Where a ring starts, a quarter turn back from where SwiftUI starts one.
    static let twelveOClock = Angle.degrees(-90)
    /// The lean of the oversized symbol on a card with no artwork.
    static let watermark = Angle.degrees(-10)
}

// MARK: - Shadows

/// A shadow keeps something readable over a picture or lifts what has focus. Nothing else casts one.
struct DropShadow {
    let color: Color
    let radius: CGFloat
    let y: CGFloat

    /// Tight around type and page dots on bare artwork: part of the letterform, not a halo.
    static let typeContour = DropShadow(color: .black.opacity(0.65), radius: 1.5, y: 1)
    /// The same for a logo, a shape big enough that the tight one reads as a rendering fault.
    static let logoContour = DropShadow(color: .black.opacity(0.45), radius: 7, y: 2)
    /// Under a library card.
    static let card = DropShadow(color: .black.opacity(0.2), radius: 8, y: 4)
    /// Under the control that has focus on Apple TV.
    static let focusLift = DropShadow(color: .black.opacity(0.4), radius: 18, y: 12)

    /// Under a small mark on the video: the bar's handle, a seek's chevrons and label.
    static func playerMark(_ u: CGFloat) -> DropShadow {
        DropShadow(color: .playerShadow, radius: 6 * u, y: 2 * u)
    }
    /// Under something big on the video: the paused glyph, the scrubbed time and its picture.
    static func playerFloat(_ u: CGFloat) -> DropShadow {
        DropShadow(color: .playerShadow, radius: 14 * u, y: 4 * u)
    }
    /// The light a scrub's hollow handle gives off, in the artwork's color.
    static func playerGlow(_ color: Color, radius: CGFloat) -> DropShadow {
        DropShadow(color: color.opacity(0.5), radius: radius, y: 0)
    }

    func opacity(_ opacity: Double) -> DropShadow {
        DropShadow(color: color.opacity(opacity), radius: radius, y: y)
    }
}

extension View {
    func dropShadow(_ shadow: DropShadow) -> some View {
        self.shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
    }
}

// MARK: - Rims

extension InsettableShape {
    /// The one-point rim of a card, a chip, a badge or a tile, drawn inside its edge.
    func hairline(_ color: Color = .separator) -> some View {
        strokeBorder(color, lineWidth: 1)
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

    /// An app-icon tile's corner, in the Home Screen's own proportion.
    static func iconTile(_ size: CGFloat) -> CGFloat { size * 0.225 }
}

/// Symbols and small marks that keep one size whatever the text size.
enum IconSize {
    /// Leading a row.
    static let row: CGFloat = 18
    /// Leading a server's two-line row.
    static let server: CGFloat = 22
    /// Over the name on a server's page.
    static let lockup: CGFloat = 32
    /// The box around a symbol on a library's card and beside Settings in the sidebar.
    static let chip: CGFloat = 36
    /// The oversized symbol on a card with no artwork.
    static let watermark: CGFloat = 92
    /// The dot that says a server is connected.
    static let led: CGFloat = 8
    /// A subtitle color to pick.
    static let swatch: CGFloat = 20
}

/// What is drawn on a tile's artwork.
enum TileMark {
    #if os(tvOS)
    static let badge: CGFloat = 36
    static let badgeInset = Space.s12
    /// Around the badge as an episode is watched, and around the tile that is playing.
    static let ring: CGFloat = 3
    #else
    static let badge: CGFloat = 22
    static let badgeInset = Space.s8
    /// Around the badge as an episode is watched, and around the tile that is playing.
    static let ring: CGFloat = 2
    #endif
    static let progressBar: CGFloat = 5
}

enum ControlHeight {
    /// A form's field, and the button under it. Both grow with the text size.
    static let form: CGFloat = 50
}

/// How long a loading line is when it does not fill its place. Its height is its font's.
enum StubWidth {
    static let word: CGFloat = 64
    static let line: CGFloat = 200
}

/// How much a loading placeholder stands in for, until the real count is known.
enum StubCount {
    /// Rows of a wall of posters or library cards.
    static let gridRows = 3
    static let searchRows = 2
    static let videoRows = 2
    /// Tiles on a shelf whose width is not measured yet.
    static let shelfTiles = 4
    static let overviewLines = 4
    static let seasons = 2
    static let servers = 2
    /// Lines under a picture: its name, then its length or its place in the season.
    static let tileLines = 2
    /// How wide the light crossing a placeholder is, against the placeholder.
    static let sweepBand: CGFloat = 0.35
}

/// How many lines a text may take before it is cut.
enum LineLimit {
    static let title = 2
    /// Why the player's shelf has no episodes.
    static let shelfNotice = 3
    /// The raw error under a playback failure.
    static let errorDetail = 4
    static func heroOverview(idiom: AppIdiom) -> Int { idiom == .tv ? 5 : 3 }
    /// On a detail page, before More opens the rest.
    static func overview(idiom: AppIdiom) -> Int { idiom == .compact ? 4 : 10 }
    /// Two measurements of one text can differ by a rounding this big without anything being cut.
    static let slop: CGFloat = 0.5
}

/// How far a line may shrink before it is cut.
enum MinimumScale {
    static let title: CGFloat = 0.7
    /// A pairing code is never cut.
    static let code: CGFloat = 0.5
}

/// The light on the sample subtitle in Settings.
enum StageLights {
    static let fadeSeconds: TimeInterval = 0.45
    /// Before the sample has been drawn once.
    static let cueHeight: CGFloat = 24
    /// How far the pool under the sample reaches past it.
    static let poolSpread: CGFloat = 52
    /// The pool is drawn once at this size, then stretched.
    static let poolDrawn: CGFloat = 100
    /// How far down the screen the light may stand, however high or low the subtitle is.
    static let spotRange: ClosedRange<CGFloat> = 0.12...0.94
    /// The light's radius against the screen's shorter side.
    static let spotRadius: CGFloat = 0.55
    /// How far past the light the room is still getting darker.
    static let dimReach: CGFloat = 1.5
    /// How much of the subtitle's height the pool takes, and how far below its middle it lies.
    static let poolHeight: CGFloat = 0.8
    static let poolDrop: CGFloat = 0.75
    /// The lights wait for the page to finish sliding in.
    static let onset: Duration = .milliseconds(300)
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
        Space.s16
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
        idiom == .regular ? 52 : ControlHeight.form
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

/// The widest picture asked of a server, in pixels, by where it is drawn.
enum ImageWidth {
    static let tile = 600
    static let searchPoster = 400
    static let searchStill = 500
    static let libraryCard = 1200
    static let heroBackdrop = 1600
    /// Pixels to a point on the sharpest screen.
    static let sharpestScale: CGFloat = 3
    /// A focused poster on Apple TV is drawn larger than its box.
    static let focusLiftHeadroom: CGFloat = 1.15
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
    /// `Gradient.footerFrost`'s stops as numbers, for `TileFooterBlur`, which bakes the same frost
    /// into the poster.
    static let footerFrostRamp: [(location: Double, strength: Double)] =
        [(0, 0), (0.35, 0.15), (0.6, 0.55), (0.82, 0.9), (1, 1)]
    /// Caption/progress insets inside the frosted footer — shared by `MediaTile` and the
    /// `GlassSurface` preview tile so the two can't drift apart. Horizontal inset equals
    /// `Radius.tile`: the caption and the bar share ONE left edge (a bar-only extra inset
    /// mis-aligned them, device-caught), and at the radius line the bar's ends clear the
    /// corner curvature the tvOS focus lift magnifies. One value serves both constraints.
    static let footerCaptionInsetX: CGFloat = 12
    static let footerCaptionInsetBottom: CGFloat = 7
}

/// The frost `TileFooterBlur` bakes into a poster, fading in along `HomeShelf.footerFrostRamp`.
enum FooterFrost {
    /// How much of the poster it covers, matched to the footers on Home and on a series page.
    static let captionedHeight = 0.34
    static let barOnlyHeight = 0.27
    /// The blur against the poster's height, in pixels.
    static let blurDivisor = 14.0
    static let blurRange = 9...51
    /// The dark it is mixed with, and how much of it, out of 255.
    static let tint = (red: 24, green: 24, blue: 26)
    static let tintStrength = 56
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
    static let s16: CGFloat = 16
    static let s22: CGFloat = 22
    static let s30: CGFloat = 30
    static let s40: CGFloat = 40
}

/// The room around the word in a badge.
enum BadgeInset {
    static let x = Space.s8
    static let y = Space.s3
}

extension View {
    /// A read-only label on a soft capsule: status pills, progress notes. The font
    /// and color stay with the role; this is the shape, fill and padding.
    func capsuleLabel() -> some View {
        #if os(tvOS)
        let padding = (h: Space.s16, v: Space.s12)
        #else
        let padding = (h: Space.s12, v: Space.s8)
        #endif
        return self
            .padding(.horizontal, padding.h)
            .padding(.vertical, padding.v)
            .background(Color.fill, in: Capsule(style: .continuous))
    }

    /// A small boxed word: 4K or CC on a hero, Forced or SDH in a track menu. The font and color
    /// stay with the role.
    func badgeLabel(fill: Color, rim: Color = .clear) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.badge, style: .continuous)
        return self
            .padding(.horizontal, BadgeInset.x)
            .padding(.vertical, BadgeInset.y)
            .background(fill, in: shape)
            .overlay(shape.hairline(rim))
    }
}

extension Duration {
    /// A later turn of the run loop, by when the hidden first frame `ArtworkFadeIn` fades from has
    /// been committed.
    static let untilHiddenFrameCommits = Duration.milliseconds(1)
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

    /// One state of the same place fading into another: the player's scrim, ring and transport
    /// swaps, a menu row's spinner into its check, Search's scopes into its results.
    static let stateCrossfade = Animation.easeInOut(duration: 0.2)

    /// Full-screen player cover crossfade — the reload spinner and the track-switch failure
    /// overlay, both full-bleed covers gated on a flag over the live floor.
    static let playerCoverFade = Animation.easeInOut(duration: 0.3)

    /// Focus chrome timing, for the lift and for the platter and ink inside the control. Gaining
    /// focus runs faster than losing it, as the system's own focus animations do, so a moving
    /// focus leaves a trail behind it.
    static func tvFocusChrome(_ focused: Bool) -> Animation {
        .spring(duration: focused ? 0.2 : 0.35, bounce: 0)
    }

    /// The player sliding up over the app and back down: one spring, matching the system cover.
    static let playerCover = Animation.spring(duration: 0.45, bounce: 0)
    /// That slide down, carried on at the speed a pull let go of it.
    static func playerCover(velocity: Double) -> Animation {
        .interpolatingSpring(duration: 0.45, bounce: 0, initialVelocity: velocity)
    }
    /// A pull that was let go too early, going back. No bounce: the card is unclamped, so an
    /// overshoot would lift it past its rest and show the app under it.
    static let playerReturn = Animation.spring(duration: 0.4, bounce: 0)
    static func playerReturn(velocity: Double) -> Animation {
        .interpolatingSpring(duration: 0.4, bounce: 0, initialVelocity: velocity)
    }
    /// Reduce Motion's stand-in for the player's slides: it fades in, and out a little faster.
    static let playerFadeIn = Animation.easeOut(duration: 0.2)
    static let playerFadeOut = Animation.easeOut(duration: 0.15)

    /// A track menu growing out of its chip. It leaves faster than it arrives, without the bounce.
    static let menuOpen = Animation.spring(duration: 0.35, bounce: 0.15)
    static let menuClose = Animation.spring(duration: 0.24, bounce: 0)
    /// The shelf leaving, faster than the `organicSettle` it arrives on.
    static let shelfClose = Animation.spring(response: 0.3, dampingFraction: 1)
    /// The chips clearing out of the way of the scrubbed time rising into their place.
    static let chipsClear = Animation.easeOut(duration: 0.1)
    /// The pause bars folding into the play triangle and back.
    static let pausedGlyphMorph = Animation.snappy(duration: 0.32)
    static let pausedFade = Animation.easeOut(duration: PlayerFade.paused)
    /// A button's symbol turning into another.
    static let symbolSwap = Animation.default
    /// A click step or a double-tap burst: the head springs to its new place while the time rolls.
    static let playerStep = Animation.snappy(duration: 0.25, extraBounce: 0)
    /// A scrim's centred content rising in.
    static let scrimRise = Animation.timingCurve(0.2, 0.85, 0.2, 1, duration: 0.42)
    /// The bar's head crossing to where a seek lands: it leaves at once and settles on arrival.
    static func scrubTravel(duration: TimeInterval) -> Animation {
        .timingCurve(0.2, 0, 0, 1, duration: duration)
    }

    /// The sample subtitle and its light following a change of style.
    static let subtitleGlide = Animation.smooth(duration: 0.28)
    /// The lights over the Subtitles settings coming up and going down.
    static let stageLights = Animation.smooth(duration: StageLights.fadeSeconds)
    /// The app settling into place as the launch stage opens.
    static func launchSettle(duration: TimeInterval) -> Animation {
        .timingCurve(0.33, 1, 0.68, 1, duration: duration)
    }
    /// Skip Intro's fill draining until the button hides.
    static func promptCountdown(duration: TimeInterval) -> Animation { .linear(duration: duration) }
    static func marquee(travel: CGFloat, pace: MarqueePace) -> Animation {
        .linear(duration: travel / pace.pointsPerSecond).delay(pace.startDelay).repeatForever(autoreverses: false)
    }
    static let skeletonSweep = Animation.linear(duration: 1.35).repeatForever(autoreverses: false)
    static let captionSweep = Animation.linear(duration: 2.4).repeatForever(autoreverses: false)
}

extension ControlSize {
    /// The spinner over an empty screen while the app starts.
    static let launchSpinner = ControlSize.large
    /// The spinner where a menu row's check goes.
    static let menuSpinner = ControlSize.small
    /// A button on the line of text it answers: the retry beside a notice.
    static let besideText = ControlSize.small
}
