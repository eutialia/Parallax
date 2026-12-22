import SwiftUI

/// Dynamic-Type-aware custom font sizing.
///
/// `Font.system(size:weight:design:)` is a FIXED point size — it ignores the user's
/// text-size setting. The design specifies custom display sizes (e.g. the 52pt hero
/// title) that must keep their *magnitude* yet still scale for accessibility. The
/// system-provided way to do that is `@ScaledMetric`, which scales a base value along a
/// chosen text style's Dynamic Type ramp. This wraps that in a one-liner so call sites
/// stay readable and every custom size scales the same way:
///
///     Text(title).scaledFont(52, relativeTo: .largeTitle, weight: .heavy)
///
/// Prefer a plain text style (`.font(.title2)`, `.headline`, …) whenever the design size
/// is close to a standard one — those already scale. Reach for `scaledFont` only for
/// bespoke display sizes that have no nearby text style.
extension View {
    func scaledFont(
        _ size: CGFloat,
        relativeTo textStyle: Font.TextStyle,
        weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> some View {
        modifier(ScaledFont(size: size, relativeTo: textStyle, weight: weight, design: design))
    }
}

/// tvOS-tamed type for the dense settings / auth row surfaces. The iOS semantic styles balloon on
/// the 10-foot UI (`.headline` ≈ 38pt), reading oversized against the whole screen — so tvOS gets
/// fixed, calmer sizes. They stay ON or ABOVE Apple's tvOS legibility ramp, though: the HIG sets a
/// 23pt MINIMUM / 29pt default at 10 feet (Caption 2 = 23, Caption 1 = 25, Body = 29, Callout = 31),
/// so the smallest tokens here floor at 23 — anything dimmer/smaller is unreadable from the couch.
/// iOS keeps the semantic styles unchanged. One home for these so the row surfaces can't drift apart.
extension Font {
    /// Primary row/card title (servers, sources, settings cards). tvOS `Callout`. iOS `.headline`.
    static var rowTitle: Font {
        #if os(tvOS)
        .system(size: 31, weight: .semibold)
        #else
        .headline
        #endif
    }

    /// Secondary caption line under a row title. tvOS `Caption 2` (the 23pt floor). iOS `.caption`.
    static var rowSubtitle: Font {
        #if os(tvOS)
        .system(size: 23, weight: .regular)
        #else
        .caption
        #endif
    }

    /// A crash report's lines, in columns.
    static let crashReport = rowSubtitle.monospaced()

    /// A settings row's body label (plain action rows). tvOS `Body` (the 29pt default). iOS `.body`.
    static var rowBody: Font {
        #if os(tvOS)
        .system(size: 29, weight: .regular)
        #else
        .body
        #endif
    }

    /// The label of a row that stands out from its neighbors.
    static let rowBodyEmphasized = rowBody.weight(.semibold)

    /// The centered secondary line under the auth brand mark ("Choose how to connect"). tvOS
    /// `Caption 1`. iOS `.subheadline`.
    static var authSubtitle: Font {
        #if os(tvOS)
        .system(size: 25, weight: .regular)
        #else
        .subheadline
        #endif
    }

    /// Uppercase group header above a settings section ("SERVERS", "STORAGE", "THIS SERVER"). tvOS
    /// `Caption 2` (the 23pt floor; all-caps per the tvOS subheading convention). iOS `.footnote` semibold.
    static var sectionHeader: Font {
        #if os(tvOS)
        .system(size: 23, weight: .semibold)
        #else
        .footnote.weight(.semibold)
        #endif
    }

    /// A connected-server / detail card's HEADER title (bigger than `.rowTitle`). tvOS sits between
    /// Callout and Headline so it leads the card. iOS `.title3` bold.
    static var cardHeaderTitle: Font {
        #if os(tvOS)
        .system(size: 34, weight: .bold)
        #else
        .title3.weight(.bold)
        #endif
    }

    /// The host/detail line under a card header. tvOS `Caption 1`. iOS `.subheadline`.
    static var cardHeaderSubtitle: Font {
        #if os(tvOS)
        .system(size: 25, weight: .regular)
        #else
        .subheadline
        #endif
    }

    /// The heading above a shelf or wall of tiles: Home and season shelves, Favorites, Search.
    /// tvOS sits between Callout and Headline so it leads the row. iOS `.title3` bold.
    static var mediaSectionTitle: Font {
        #if os(tvOS)
        .system(size: 34, weight: .bold)
        #else
        .title3.weight(.bold)
        #endif
    }

    // MARK: Detail-page open ledger (DetailMetadataSection / ItemDetailComponents)

    /// Detail prose: overview body, tagline, placeholder, AND the ledger's Director/Studios/Cast
    /// values — one size so the reading column and its values can't drift apart. tvOS 26 (the
    /// design's detail body, between Caption 1 and Body). iOS `.callout`.
    static var detailProse: Font {
        #if os(tvOS)
        .system(size: 26, weight: .regular)
        #else
        .callout
        #endif
    }

    /// A tagline over the overview, or the line where an overview is missing.
    static let detailAside = detailProse.italic()

    /// Uppercase caption heading a ledger field (GENRES, DIRECTOR, …). tvOS 19 — the design pins
    /// this caption tier BELOW the 23pt floor on purpose (de-emphasized beside 26pt values);
    /// revisit against the floor doctrine above if it reads dim from the couch. iOS `.footnote`
    /// semibold.
    static var detailLedgerLabel: Font {
        #if os(tvOS)
        .system(size: 19, weight: .semibold)
        #else
        .footnote.weight(.semibold)
        #endif
    }

    /// The player's title. A phone rides Dynamic Type; big screens pass the player's
    /// distance-scaled size.
    static func playerTitle(bigScreenSize: CGFloat?) -> Font {
        bigScreenSize.map { .system(size: $0, weight: .bold) } ?? .headline.weight(.bold)
    }

    /// The show-and-season line under the player's title. A phone rides Dynamic Type; big screens
    /// pass the player's distance-scaled size.
    static func playerTitleContext(bigScreenSize: CGFloat?) -> Font {
        bigScreenSize.map { .system(size: $0, weight: .medium) } ?? .footnote.weight(.medium)
    }

    /// A page's name in the navigation bar, at the system's inline bar-title style.
    static let barTitle = Font.headline
    /// The type glyph on a library card. Fixed: it sits in a fixed 36pt glass tile.
    static let libraryCardChip = Font.system(size: 16, weight: .semibold)

    /// A one-line notice in the page: a failed refresh, an empty state's description.
    static let notice = Font.subheadline
    /// The retry beside a notice.
    static let noticeAction = Font.subheadline.weight(.semibold)
    /// The heading of a page that has no navigation bar: a sign-in form, the full overview.
    static let pageTitle = Font.title2.weight(.bold)
    /// The overview under a hero title. The wide band has bare artwork behind it, where regular
    /// weight breaks up.
    static func heroOverview(compact: Bool) -> Font {
        compact ? .subheadline : .subheadline.weight(.semibold)
    }

    /// The facts line in a hero: year, runtime, rating.
    static let heroMetadata = Font.subheadline
    /// A filled quality badge: 4K, HDR, CC.
    static let metadataBadge = Font.caption2.weight(.bold)
    /// The item count beside a section heading.
    static let sectionCount = Font.subheadline
    /// The caption over a tile's progress bar.
    static let tileFooterCaption = Font.caption2.weight(.semibold)
    /// A glass chip that opens a menu or picks a scope: Sort, Genre, search scopes.
    static let controlChip = Font.subheadline.weight(.medium)
    /// The name under a tile: a movie, an episode, a folder.
    static let tileTitle = Font.subheadline.weight(.medium)
    /// The line under that name.
    static let tileDetail = Font.caption2
    /// The folder glyph on a folder tile. Fixed: the tile does not grow with the text size.
    static let folderGlyph = Font.system(size: 40)
    /// The label of the Play pill and the buttons beside it.
    static let actionLabel = Font.headline
    /// A row in the iPad sidebar.
    static let sidebarRow = Font.body
    /// A server's name above its rows in the iPad sidebar.
    static let sidebarSectionHeader = Font.caption.weight(.semibold)

    /// A symbol leading a row or standing over a server's name, at an `IconSize`.
    static func leadingSymbol(_ size: CGFloat = IconSize.row) -> Font { .system(size: size, weight: .medium) }
    /// The symbol on a rounded square tile, half as large as the tile.
    static func tileSymbol(on tile: CGFloat) -> Font { .system(size: tile / 2, weight: .semibold) }
    /// The check in a picker's filled circle.
    static let selectionCheck = Font.system(size: SettingsMetrics.selectionCircle / 2, weight: .bold)
    /// The oversized symbol on a card with no artwork.
    static let watermark = Font.system(size: IconSize.watermark)
    /// The symbol in one of the player's glass discs. A wide one, like the arrows with a bar, is
    /// drawn smaller to look the same size.
    static func playerDisc(_ diameter: CGFloat, wideSymbol: Bool) -> Font {
        .system(size: diameter * (wideSymbol ? 0.42 : 0.46), weight: .semibold)
    }

    /// The debug overlay's rows.
    static let debugOverlay = Font.footnote

    /// The name under a Settings header's icon tile.
    static var lockupTitle: Font {
        #if os(tvOS)
        .title3.bold()
        #else
        .cardHeaderTitle
        #endif
    }

    /// The line under a Settings header's name.
    static var lockupSubtitle: Font {
        #if os(tvOS)
        .body
        #else
        .cardHeaderSubtitle
        #endif
    }

    /// A server's status or version pill.
    static var statusPill: Font {
        #if os(tvOS)
        .system(size: 23, weight: .semibold)
        #else
        .footnote.weight(.semibold)
        #endif
    }

    /// A settings row's trailing value: an address, a count, a size.
    static var rowValue: Font {
        #if os(tvOS)
        .system(size: 25, weight: .regular)
        #else
        .subheadline
        #endif
    }

    /// A size that updates in place. The digits keep one width.
    static let rowCounter = rowValue.monospacedDigit()

    /// A small text button at the end of a row: Clear, Show, Hide.
    static let rowValueAction = rowValue.weight(.semibold)

    /// The chevron closing a settings row.
    static var rowChevron: Font {
        #if os(tvOS)
        .subheadline.weight(.semibold)
        #else
        .rowSubtitle.weight(.semibold)
        #endif
    }

    /// What a form is doing or why it stopped: pairing status, a retry message.
    static let formStatus = Font.callout
    /// A field's error under a form.
    static let formError = Font.footnote
    /// The symbol heading a failed form step.
    static let statusGlyph = Font.largeTitle
    /// A long plain text to read through: a licence, a diagnostics log.
    static let plainText = Font.footnote.monospaced()

    /// The check or play glyph in a tile's corner badge. Fixed: it sits in a fixed disc.
    static var tileBadgeGlyph: Font {
        #if os(tvOS)
        .system(size: 17, weight: .bold)
        #else
        .system(size: 10, weight: .bold)
        #endif
    }

    /// The overview's More/Less action. Sentence case in the label color, so it cannot be read as
    /// one of the uppercase field labels under it. tvOS `Caption 2` semibold. iOS `.footnote` semibold.
    static var detailAffordance: Font {
        #if os(tvOS)
        .system(size: 23, weight: .semibold)
        #else
        .footnote.weight(.semibold)
        #endif
    }
}

#if os(tvOS)
/// The faces of a long text the remote scrolls through (`FocusableScrollText`).
extension UIFont {
    /// Prose: the full overview.
    static var readingProse: UIFont { .preferredFont(forTextStyle: .callout) }
    /// `Font.plainText`'s twin.
    static var plainText: UIFont {
        .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
    }
}
#endif

/// The track menu's type. The panel measures its rows before it opens, so each font has the UIKit
/// twin the measurement uses. Apple TV has no Dynamic Type and takes the player's own sizes; touch
/// takes the semantic styles a step under the system menu's.
enum MenuType {
    #if os(tvOS)
    static let title = PlayerMetrics.tv.labelFont
    static let check = Font.system(size: PlayerMetrics.tv.labelSize, weight: .bold)
    static let detail = PlayerMetrics.tv.tileDetailFont
    static let badge = Font.system(size: PlayerMetrics.tv.captionSize, weight: .bold)
    static var titleUIFont: UIFont { .systemFont(ofSize: PlayerMetrics.tv.labelSize, weight: .semibold) }
    static var detailUIFont: UIFont { .systemFont(ofSize: PlayerMetrics.tv.captionSize) }
    static var badgeUIFont: UIFont { .systemFont(ofSize: PlayerMetrics.tv.captionSize, weight: .bold) }
    #else
    static let title = Font.footnote.weight(.semibold)
    static let check = Font.footnote.weight(.bold)
    static let detail = Font.caption2
    static let badge = Font.metadataBadge
    static var titleUIFont: UIFont { preferred(.footnote, weight: .semibold) }
    static var detailUIFont: UIFont { preferred(.caption2, weight: .regular) }
    static var badgeUIFont: UIFont { preferred(.caption2, weight: .bold) }

    private static func preferred(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style)
        let descriptor = base.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }
    #endif
}

/// The player's type, at the sizes `PlayerMetrics` fits to the screen.
extension PlayerMetrics {
    /// What a control or a prompt says, and the loading caption.
    var labelFont: Font { .system(size: labelSize, weight: .semibold) }
    /// A tile's title on the shelf, and the chapter under the scrubbed time.
    var tileTitleFont: Font { .system(size: labelSize, weight: .medium) }
    var tileDetailFont: Font { .system(size: captionSize) }
    /// Why the shelf has no episodes.
    var noticeFont: Font { .system(size: labelSize) }
    /// The second line of the loading caption. The digits keep one width.
    var captionFont: Font { .system(size: captionSize, weight: .medium).monospacedDigit() }
    /// Times at the ends of the bar, and how far a double-tap has gone. The digits keep one width.
    var clockFont: Font { labelFont.monospacedDigit() }
    var scrubClockFont: Font { .system(size: scrubBubbleSize, weight: .bold).monospacedDigit() }
    /// A chapter's number where it has no picture.
    var shelfNumberFont: Font { .system(size: shelfCardWidth * 0.17, weight: .light).monospacedDigit() }

    var chipSymbolFont: Font { .system(size: chipIconSize, weight: .semibold) }
    /// The small arrow closing a chip that opens a menu.
    var chipArrowFont: Font { .system(size: labelSize * 0.7, weight: .bold) }
    var promptSymbolFont: Font { .system(size: promptIconSize, weight: .semibold) }
    var splitPillSymbolFont: Font { .system(size: splitPillIcon, weight: .semibold) }
    var pausedSymbolFont: Font { .system(size: pausedGlyph, weight: .semibold) }
    var seekChevronFont: Font { .system(size: seekChevronSize, weight: .semibold) }

    var errorSymbolFont: Font { .system(size: errorGlyphSize, weight: .semibold) }
    var errorTitleFont: Font { .system(size: titleSize, weight: .bold) }
    var errorBodyFont: Font { .system(size: errorBodySize) }
    var errorDetailFont: Font { .system(size: errorDetailSize, design: .monospaced) }
}

extension HeroTitle {
    enum Scale {
        case home
        case detail

        // tv sizes anchor the hero to the tvOS type ramp (HIG Title 1 = 76pt) — the 10-foot
        // canvas needs ~1.5× the iPad point size, same ramp the shelf headers adopted (audit C2).
        // iPad-sized hero type on tv was the audit's C1/C3 defect class, missed here.
        fileprivate func pointSize(idiom: AppIdiom) -> CGFloat {
            switch self {
            case .home:
                switch idiom {
                // The portrait poster behind the compact band already carries the title lettering,
                // so the text is its caption, not a second wordmark.
                case .compact: 24
                case .regular: 52
                case .tv: 76
                }
            case .detail:
                switch idiom {
                case .compact: 30
                case .regular: 48
                case .tv: 70
                }
            }
        }

        fileprivate func weight(idiom: AppIdiom) -> Font.Weight {
            self == .home && idiom == .compact ? .bold : .heavy
        }
    }
}

extension View {
    /// A hero's title set in text.
    func heroTitleType(_ scale: HeroTitle.Scale, idiom: AppIdiom) -> some View {
        scaledFont(scale.pointSize(idiom: idiom), relativeTo: .largeTitle, weight: scale.weight(idiom: idiom))
    }

    /// The check closing the picked row. An Apple TV list row owns its size and its focused color.
    func rowCheckmarkType() -> some View {
        #if os(tvOS)
        fontWeight(.semibold)
        #else
        font(.rowBodyEmphasized).foregroundStyle(Color.label)
        #endif
    }

    /// The uppercase line over a hero title.
    func heroEyebrowType() -> some View {
        font(.caption.weight(.bold)).tracking(1.5)
    }

    /// The Quick Connect code. Tracking also trails the last digit, which would sit the code
    /// off the chip's center, so the trailing gap is cancelled.
    func pairingCodeType() -> some View {
        scaledFont(56, relativeTo: .largeTitle, weight: .bold, design: .monospaced)
            .tracking(8)
            .padding(.trailing, -8)
    }

    /// The address typed into another device to fetch diagnostics.
    func handoffAddressType() -> some View {
        font(.system(size: 46, weight: .semibold, design: .monospaced)).textCase(.lowercase)
    }

    /// The app's name under the brand tile.
    func brandTitleType() -> some View {
        scaledFont(30, relativeTo: .title, weight: .bold)
    }

    /// The small uppercase label voice: Settings group headers, browse-wall groups, detail field
    /// labels, dividers. The font and color stay with the role; this is the casing and spacing.
    func capsLabel() -> some View {
        textCase(.uppercase).tracking(0.5)
    }
}

private struct ScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(size: CGFloat, relativeTo textStyle: Font.TextStyle, weight: Font.Weight, design: Font.Design) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: textStyle)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: design))
    }
}
