import SwiftUI
import ParallaxFeatures

/// Every player dimension derived from the design's unit scale `u = width / 1920`.
/// The big-screen player (tvOS + iPad) is authored at a 1920-wide base; tvOS renders
/// at `u = 1.0`, a 1366-wide iPad at `u ≈ 0.711`, so the two platforms stay visually
/// identical — just scaled. Control sizes at u=1.0 target the HIG's tvOS metrics:
/// 66pt buttons (the documented default; 56 is the floor), ≥23pt text, and gaps sized
/// so the focus lift can't crowd a neighbour. The iPhone player is authored
/// separately: its round-button sizes are the fixed `phone*` statics below, but its
/// chips and progress bar reuse these formulas at the fixed `.phone` scale.
struct PlayerMetrics: Equatable {
    /// Which layout family the metrics belong to. Stored because `u` alone can't
    /// tell the classes apart (phone's fixed 0.7 ≈ a 12.9" iPad's 0.711) and a few
    /// metrics — subtitles — anchor on viewing distance, not canvas scale.
    enum DeviceClass { case phone, pad, tv }

    let u: CGFloat
    let deviceClass: DeviceClass

    /// Big-screen metrics for an actual point width, clamped so a small multitasking
    /// iPad window never shrinks controls below iPhone readability and tvOS never exceeds
    /// the 1.0 base. iPad callers pass the window's LARGER dimension (`max(width, height)`),
    /// not the current width — controls keep one size across portrait/landscape, like every
    /// native app's 44pt stays 44pt; only the window class (full screen vs multitask)
    /// changes the scale.
    init(width: CGFloat) {
        self.u = min(max(width / 1920, Self.padMinScale), 1.0)
        self.deviceClass = .pad
    }

    /// Floor for the big-screen scale on iPad (1248pt equivalent), so an 11-inch iPad and
    /// multitasking windows keep comfortable touch controls instead of shrinking past iPhone.
    static let padMinScale: CGFloat = 0.65

    private init(u: CGFloat, deviceClass: DeviceClass) {
        self.u = u
        self.deviceClass = deviceClass
    }

    /// Fixed iPhone scale for metrics the phone shares with the big-screen formulas (track
    /// thickness, handles, reveal slide). Buttons, chips, and text use the `phone*` statics.
    static let phone = PlayerMetrics(u: 0.7, deviceClass: .phone)
    /// tvOS full scale.
    static let tv = PlayerMetrics(u: 1.0, deviceClass: .tv)

    /// Device-correct metrics for a player surface — the one place the player maps
    /// hardware to a layout family: tvOS full scale, iPad from the window's larger
    /// dimension, iPhone the fixed phone scale. Deliberately `UIDevice`-based, not
    /// size-class-based (a Pro Max in landscape reports `.regular` but must stay on
    /// the phone layout) — mirroring `PlayerControlsView`'s split.
    /// `@MainActor` for `UIDevice.current`: the `View`-body callers were already
    /// isolated; the annotation keeps that guarantee explicit on this plain struct.
    @MainActor
    static func forSurface(_ size: CGSize) -> PlayerMetrics {
        #if os(tvOS)
        .tv
        #else
        UIDevice.current.userInterfaceIdiom == .pad
            ? PlayerMetrics(width: max(size.width, size.height))
            : .phone
        #endif
    }

    // Layout (big screens; phone resolves to the fixed `phone*` statics so ONE
    // metric-parameterized HUD builder serves both layouts — see `PlayerControlsView`).
    /// 80 at u=1.0 — the documented tvOS side safe-area inset; the full-width track
    /// and the control row both end on it. iPhone uses the compact `phonePadX`.
    var padX: CGFloat { deviceClass == .phone ? Self.phonePadX : 80 * u }
    /// Directional HUD reveal distance: the top bar parks this far above its resting
    /// spot while hidden, the bottom rows this far below (the center transport stays
    /// put), so show/hide converges on the video instead of one flat fade.
    var hudSlide: CGFloat { 12 * u }
    /// Big screens keep this equal to `tabRowBottom` (top and bottom chrome carry
    /// the same edge margin; the top bar adds the latched status-bar inset on top).
    /// iPhone diverges — its top bar (`phoneTopBarTop`) and tab row (`phoneTabRowBottom`)
    /// are authored independently.
    var topBarTop: CGFloat { deviceClass == .phone ? Self.phoneTopBarTop : 54 * u }
    /// Where the shelf's tabs rest, under the bar's times.
    var tabRowBottom: CGFloat { deviceClass == .phone ? Self.phoneTabRowBottom : 54 * u }
    /// The tabs are chips.
    var tabHeight: CGFloat { chipHeight }
    /// Between the bar's times and the tabs, symmetric with `chipBarGap` above the bar.
    var barTabGap: CGFloat { chipBarGap }
    /// Vertical gap between the tab row and the open shelf cards under it.
    var tabShelfGap: CGFloat {
        switch deviceClass {
        case .phone: 12
        case .pad: 18 * u
        case .tv: 28
        }
    }
    /// Horizontal gap between cards in the open shelf. Apple TV's cards lift on focus,
    /// so they keep a wider focus-safe gap (HIG floor 40pt).
    var shelfCardGap: CGFloat {
        switch deviceClass {
        case .phone: 12
        case .pad: 20 * u
        case .tv: 48
        }
    }
    /// A shelf card's width; its picture is 16:9.
    var shelfCardWidth: CGFloat { deviceClass == .phone ? 168 : 300 * u }

    /// The size of everything the player labels: chips, times, the line under the title, a card's
    /// name, a scrubbed chapter, a loading caption. 24 at u=1.0 clears the HIG's 23pt tvOS text
    /// floor; iPhone fixes at 14pt.
    var labelSize: CGFloat { deviceClass == .phone ? 14 : 24 * u }
    /// The quieter line under a label.
    var captionSize: CGFloat { deviceClass == .phone ? 11 : 20 * u }

    /// 24 at u=1.0 — the HIG's spacing floor for bezel-less controls, so a focused chip's lift
    /// and shadow clear its neighbour.
    var chipsGap: CGFloat { 24 * u }
    /// Top-bar HStack spacing: the big layout uses `chipsGap`; iPhone its own compact gap.
    var topBarGap: CGFloat { deviceClass == .phone ? Self.phoneTopBarGap : chipsGap }
    /// Chip-row HStack spacing: the big layout uses `chipsGap`; iPhone its own compact gap.
    var chipRowGap: CGFloat { deviceClass == .phone ? Self.phoneChipRowGap : chipsGap }
    /// Trailing gap before the top bar's leading title clears the AirPlay pill. iPhone
    /// keeps a small floor (`Space.s8`) so a long title can't kiss the pill; big screens
    /// have room to let the `Spacer` fully collapse.
    var topBarSpacerMin: CGFloat { deviceClass == .phone ? Space.s8 : 0 }

    /// The full-HUD scrubber's resting placement — derived bottom-up from the tab row and
    /// `barTabGap` so both the full HUD and the lone scrub bar land on the same screen point.
    var scrubberInsetX: CGFloat { deviceClass == .phone ? Self.phonePadX : padX }
    var scrubberBottom: CGFloat { tabRowBottom + tabHeight + barTabGap }

    // Progress
    var trackHeight: CGFloat { 8 * u }
    /// The track's row, sized for the tallest handle of any mode, so the track's centre holds
    /// still across normal, focused and scrub.
    var progressTrackRowHeight: CGFloat { max(trackHeight + 22 * u, handleDiameterFocused + 6 * u) }
    var progressLabelGap: CGFloat { 6 * u }
    /// The times' row under the track. Fixed, so the bar's height is known to everything that
    /// stacks on it.
    var timeRowHeight: CGFloat { (labelSize * 1.25).rounded(.up) }
    /// The whole bar: the track's row and the times under it.
    var progressHeight: CGFloat { progressTrackRowHeight + progressLabelGap + timeRowHeight }
    /// The chips rest this far above the bar.
    var chipBarGap: CGFloat { deviceClass == .phone ? 8 : 16 * u }
    var chipsBottom: CGFloat { scrubberBottom + progressHeight + chipBarGap }
    /// The Skip and Next Episode button rests above the chips, so the two never meet when the
    /// controls come up under it.
    var segmentPromptBottom: CGFloat { chipsBottom + chipHeight + (deviceClass == .phone ? 12 : 24 * u) }
    var progressRowGap: CGFloat { 20 * u }
    var chapterTickWidth: CGFloat { 3 * u }
    var handleDiameter: CGFloat { 22 * u }
    var handleDiameterFocused: CGFloat { 26 * u }
    var scrubHandleWidth: CGFloat { 7 * u }
    /// How far the handle stands out of the bar while it is dragged.
    var scrubHandleOverhang: CGFloat { 22 * u }
    /// The outline of the hollow handle a scrub leaves where it would land.
    var ghostHandleStroke: CGFloat { 2 * u }
    /// The soft light around that hollow handle.
    var ghostHandleGlow: CGFloat { 7 * u }
    /// How close the two handles come before they read as one.
    var handleClearance: CGFloat { 14 * u }
    /// The ring around the handle while the bar has focus.
    var handleFocusRing: CGFloat { 3 * u }
    /// The flare as a seek lands, against the handle's longer side.
    static let landingBloom: CGFloat = 1.9
    /// The couch-tuned tvOS ratio (44 vs the 24u labels, under 2× — the old 54 dwarfed
    /// them) read oversized at handheld distance: riding `44u`, the phone's fixed 0.7
    /// put the bubble at 30.8 — louder than the 26.6 title. Same fork the chips took
    /// from `72u`: phone fixed at 24 (~1.4× its 16.8 labels), iPad eased to 36u
    /// (~22–26 full screen), tv keeps 44.
    var scrubBubbleSize: CGFloat {
        switch deviceClass {
        case .phone: 24
        case .pad: 36 * u
        case .tv: 44
        }
    }
    /// Between the picture, the time and the chapter over a scrub.
    var scrubBubbleGap: CGFloat { 10 * u }
    var scrubBubbleLineHeight: CGFloat { scrubBubbleSize * 1.2 }

    // Scrub preview thumbnail card above the playhead during continuous scrubs.
    /// Landscape iPhone (393pt tall) leaves ~310pt above the bar; 96pt keeps breathing room.
    /// Apple TV at 180pt gives a 320×180 (16:9) card.
    var scrubPreviewHeight: CGFloat {
        switch deviceClass {
        case .phone: 96
        case .pad: max(96, 144 * u)
        case .tv: 180
        }
    }
    var scrubPreviewCornerRadius: CGFloat { deviceClass == .phone ? 8 : 12 * u }

    /// Size of the preview card for a video with display `aspectRatio` (`width / height`),
    /// clamped to `0.5...2.5` so extreme or degenerate values cannot blow out the bubble.
    nonisolated static let scrubPreviewAspectRange: ClosedRange<Double> = 0.5...2.5

    func scrubPreviewSize(aspectRatio: Double) -> CGSize {
        let clamped: Double
        if aspectRatio.isFinite, aspectRatio > 0 {
            clamped = min(max(aspectRatio, Self.scrubPreviewAspectRange.lowerBound),
                          Self.scrubPreviewAspectRange.upperBound)
        } else {
            clamped = 16.0 / 9.0
        }
        let h = scrubPreviewHeight
        return CGSize(width: (h * clamped).rounded(), height: h)
    }

    // Centre transport (big screens; iPhone uses its fixed `phoneTransport*` statics
    // so the shared transport builder reads `m.transport*` for both layouts).
    var transportSkip: CGFloat { deviceClass == .phone ? Self.phoneTransportSkip : 84 * u }
    var transportPlay: CGFloat { deviceClass == .phone ? Self.phoneTransportPlay : 120 * u }
    var transportGap: CGFloat { deviceClass == .phone ? Self.phoneTransportGap : 68 * u }
    /// The full transport row, episode buttons included: the play disc and the loading ring
    /// both clear a fold by this one box so they keep swapping in place.
    var transportFootprint: CGSize {
        CGSize(width: transportPlay + 2 * (transportSkip + transportGap), height: transportPlay)
    }
    /// tvOS paused-status glyph (PlayerPausedOverlay) — matches the big-screen play
    /// disc's glyph proportion (`transportPlay × 0.46`).
    var pausedGlyph: CGFloat { 55 * u }

    /// The smallest area a finger can hit, per the HIG. A touch control may draw smaller than
    /// this; its tap target pads out to it.
    static let tapTarget: CGFloat = 44

    /// What Apple's glass button adds around its label: on every side of a circle, above and below
    /// a capsule. Subtracted from the label, so a button comes out the size it is given.
    #if os(tvOS)
    static let glassInset: CGFloat = 15
    #else
    static let glassInset: CGFloat = 7
    #endif
    /// The same at the ends of a capsule.
    #if os(tvOS)
    static let glassInsetX: CGFloat = 30
    #else
    static let glassInsetX: CGFloat = 12
    #endif

    // Buttons / chips — the system's own 66 on Apple TV, which is the least its glass button takes,
    // and ~42–46pt on iPad (with `padMinScale = 0.65`).
    var closeSize: CGFloat { deviceClass == .phone ? Self.phoneCloseSize : 64 * u }
    // iPhone chips are authored at fixed sizes (the `phoneChip*` statics) so the bottom stack
    // fits comfortably on a 393pt landscape iPhone with the shelf open.
    var chipHeight: CGFloat {
        switch deviceClass {
        case .phone: Self.phoneChipHeight
        case .pad: 64 * u
        case .tv: 66
        }
    }
    var chipGap: CGFloat { deviceClass == .phone ? Self.phoneChipGap : 9 * u }
    var chipIconSize: CGFloat { deviceClass == .phone ? Self.phoneChipIconSize : 26 * u }
    /// Indeterminate spinner size for the chip's glyph slot: the 10-foot chip carries a 26pt
    /// glyph where `.small` reads as a speck; touch chips use `.small`.
    var chipSpinnerSize: ControlSize { deviceClass == .tv ? .regular : .small }

    // Split pill — as tall as the Close disc it shares the top bar with.
    var splitPillHeight: CGFloat { closeSize }
    var splitPillSegment: CGFloat { deviceClass == .phone ? 48 : 76 * u }
    var splitPillIcon: CGFloat { deviceClass == .phone ? 17 : 26 * u }

    // Title
    /// The HUD's title on iPad and Apple TV, and the error scrim's on every device. The iPhone
    /// HUD's title is a 17pt bar label instead.
    var titleSize: CGFloat { 34 * u }

    // Subtitles (client-rendered overlay — SubtitleOverlayView). Cue size tracks
    // viewing distance, not canvas scale, so each class anchors its own value:
    // one u-coefficient can't hold the iPad near its proven ~20pt (u ≈ 0.62–0.71)
    // while giving the 3-metre couch ~46pt (u = 1.0). iPad still scales with the
    // window class via u; phone is fixed like the other phone statics.
    /// tvOS 46 ≈ 4.3% of the 1080pt canvas (Apple's native player draws ~5%);
    /// iPad 32u ≈ 20–23pt full screen, floored at the phone's 20 so a small
    /// multitasking window (u clamps at 0.5 → 16) can't drop cues below the
    /// proven phone size; phone keeps the proven 20.
    var subtitleFontSize: CGFloat {
        switch deviceClass {
        case .phone: 20
        case .pad: max(20, 32 * u)
        case .tv: 46
        }
    }
    /// Cue rest distance from the bottom edge (the overlay is full-bleed).
    var subtitleBottom: CGFloat { deviceClass == .tv ? 64 : 48 }
    /// Side inset capping long lines; tvOS uses the 80pt action-safe margin.
    var subtitleInsetX: CGFloat { deviceClass == .tv ? 80 : 32 }
    var subtitleCue: SubtitleCueTuning {
        SubtitleCueTuning(pointSize: subtitleFontSize, bottom: subtitleBottom, insetX: subtitleInsetX)
    }

    // Skip Intro and Next Episode, one size of pill for both: between "Skip Intro looks stranded"
    // and "the episode title has no room". On a phone it stays well inside a portrait screen. A
    // title that doesn't fit scrolls.
    var promptWidth: CGFloat { deviceClass == .phone ? 280 : 460 * u }
    var promptPadX: CGFloat { deviceClass == .phone ? 16 : 18 * u }
    var promptIconSize: CGFloat { deviceClass == .phone ? 15 : chipIconSize }
    var promptIconGap: CGFloat { deviceClass == .phone ? 8 : 10 * u }

    // Scrims — loading ring + caption (see PlayerLoadingScrim).
    // On touch platforms the ring's diameter MATCHES the centre play/pause disc
    // (`transportPlay` / `phoneTransportPlay`) so the loading arc traces the disc's exact
    // circumference as the veil's ring and transport swap in place. On tvOS there is no centre
    // play/pause disc, and `transportPlay` gives the 10-foot ring its 120pt diameter. Still ONE
    // geometry across flavors (buffering / audio switch / stall) — only the dim differs per mode.
    var scrimRing: CGFloat { transportPlay }
    var scrimRingStroke: CGFloat { 5.5 * u }
    /// Whether the veil shows its caption (label + sublabel) under the ring. Big
    /// screens only: on a landscape iPhone (the only phone playback orientation)
    /// a center-pinned ring leaves NO room for the caption above the bottom
    /// scrubber — center + 42 (ring radius) + gap + two caption lines lands 15–43pt
    /// into the scrubber band on every phone size, and the HUD is up throughout a
    /// load. The bare centered spinner is also the system phone-player idiom
    /// (AVPlayerViewController). VoiceOver is unaffected — the scrim announces the
    /// caption from its root accessibility label, not the caption view.
    var scrimShowsCaption: Bool { deviceClass != .phone }
    var scrimCaptionGap: CGFloat { 26 * u }
    var scrimCaptionLineGap: CGFloat { 6 * u }

    // Scrims — double-tap seek flash (see PlayerSeekFlash)
    var seekChevronSize: CGFloat { 40 * u }
    var seekChevronGap: CGFloat { 2 * u }
    /// The ripple under a double-tap, before it grows.
    var seekRippleSize: CGFloat { 27 * u }
    var seekContentGap: CGFloat { 18 * u }

    /// How far the light crossing the loading caption goes to either side, against its width.
    static let captionSweepReach: CGFloat = 0.8

    // Scrims — error surface (see PlayerErrorScrim)
    /// The error surface is words to read, so it runs larger than the controls' scale: at `u`
    /// its message came out under 13pt on iPhone and iPad and 18pt on Apple TV. Its title is the
    /// HUD's `titleSize` and its buttons are HUD chips.
    private var errorU: CGFloat {
        switch deviceClass {
        case .phone: u * 1.2
        case .pad: u * 1.3
        case .tv: u * 1.35
        }
    }
    var errorChipSize: CGFloat { 78 * errorU }
    var errorGlyphSize: CGFloat { 38 * errorU }
    var errorTitleTop: CGFloat { 24 * errorU }
    var errorBodySize: CGFloat { 18 * errorU }
    var errorBodyLeading: CGFloat { errorBodySize * 0.3 }
    var errorBodyTop: CGFloat { 12 * errorU }
    var errorBodyMaxWidth: CGFloat { 520 * errorU }
    var errorDetailSize: CGFloat { 14 * errorU }
    var errorDetailLeading: CGFloat { errorDetailSize * 0.5 }
    var errorDetailTop: CGFloat { 18 * errorU }
    var errorDetailPadX: CGFloat { 16 * errorU }
    var errorDetailPadY: CGFloat { 12 * errorU }
    var errorDetailRadius: CGFloat { 10 * errorU }
    var errorDetailMaxWidth: CGFloat { 440 * errorU }
    var errorButtonsTop: CGFloat { 28 * errorU }

    // iPhone chrome layout — fixed values, not u-scaled: the phone HUD is authored at 1×
    // alongside its bespoke round-button sizes (see `PlayerControlsView.phoneControls`).
    // Named here so the phone layout has one home instead of scattered literals.
    static let phonePadX: CGFloat = 26
    static let phoneTopBarTop: CGFloat = 22
    static let phoneTopBarGap: CGFloat = 14
    static let phoneTransportGap: CGFloat = 42
    static let phoneChipRowGap: CGFloat = 8
    static let phoneTabRowBottom: CGFloat = 8
    static let phoneCloseSize: CGFloat = 40
    static let phoneTransportPlay: CGFloat = 70
    static let phoneTransportSkip: CGFloat = 48

    // iPhone chip pill — compact, fixed (see `chipHeight` and friends for why the phone
    // breaks from the `64 * u` big-screen formula).
    static let phoneChipHeight: CGFloat = 34
    static let phoneChipGap: CGFloat = 6
    static let phoneChipIconSize: CGFloat = 15
}

/// The panel a chip opens into. It is as wide as its widest row, within these.
enum MenuSize {
    #if os(tvOS)
    static let checkColumn: CGFloat = 26
    static let minWidth: CGFloat = 156
    /// A menu that ends in a sentence is wide enough to read it.
    static let footnoteMinWidth: CGFloat = 320
    static func maxWidth(isPad: Bool) -> CGFloat { 400 }
    #else
    static let checkColumn: CGFloat = 20
    static let minWidth: CGFloat = 116
    /// A menu that ends in a sentence is wide enough to read it.
    static let footnoteMinWidth: CGFloat = 230
    static func maxWidth(isPad: Bool) -> CGFloat { isPad ? 300 : 256 }
    #endif

    /// As tall as its rows, up to a ceiling and to the room over the chip it opens from. The rows
    /// are measured once a menu has opened; until then it takes a middling height.
    static func height(rows: CGFloat?, chipBottom: CGFloat) -> CGFloat {
        let rows = rows ?? 320
        #if os(tvOS)
        return min(rows, 840, max(chipBottom - 60, 280))
        #else
        return min(rows, 520, max(chipBottom - 24, 160))
        #endif
    }
}

/// The dark side of a double-tap seek (`PlayerSeekFlash`): an ellipse centered near the screen's
/// edge that fades out just past the dome's inner side, against the size it is given.
enum SeekDome {
    static let width: CGFloat = 0.46
    /// Past the top and the bottom of the screen.
    static let height: CGFloat = 1.16
    static let ellipse = CGSize(width: 2.4, height: 1.44)
    /// Where the ellipse's middle stands across the dome, from its inner side.
    static let middle: CGFloat = 0.78
    static let chevrons = 3
}
