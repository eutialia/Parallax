import SwiftUI

/// Shared geometry for the inset-grouped settings surface, so the section card, its rows, and the
/// hairlines that divide them line up from one source. Lifted from the redesign handoff (`sx.css`):
/// rows inset ~15–16pt, the inter-row hairline starts under the title past the leading glyph column.
enum SettingsMetrics {
    /// Horizontal inset of a row's content from the card edge. iOS keeps the handoff's ~16pt grouped-list
    /// inset; tvOS widens to the 10-foot scale (handoff `.tv-row{padding:0 26px}` ≈ 39pt on the 1920
    /// canvas, dialed to 34). The focus platter insets only `Space.s8` from the row, so this also sets the
    /// breathing room INSIDE the highlight chrome around the content (interior gap = rowHInset − 8).
    static var rowHInset: CGFloat {
        #if os(tvOS)
        34
        #else
        16
        #endif
    }
    /// The leading glyph's column on iPhone and iPad. Every row's title starts past it, and the
    /// hairline between rows with it.
    static let glyphColumn: CGFloat = 26
    /// A one-line row stands as tall as one with a subtitle, so a card's rows match.
    static let rowMinHeight: CGFloat = 48
    /// A section waiting for its rows holds the height of about three.
    static let loadingHeight: CGFloat = 140
    /// The diagnostics log scrolls inside this.
    static let logMaxHeight: CGFloat = 520
    /// The circle that marks a row as chosen, and its ring and dash.
    static let selectionCircle: CGFloat = 25
    static let selectionCircleStroke: CGFloat = 2.5
    /// A page's picture. Beside a tvOS settings list it is the size the system's Settings app draws
    /// the picture in its left half.
    static var lockupTile: CGFloat {
        #if os(tvOS)
        320
        #else
        64
        #endif
    }
    /// The line between two rows: one pixel.
    static func rowSeparatorHeight(displayScale: CGFloat) -> CGFloat { 1 / displayScale }
    /// Inset of the inter-row hairline so it begins under the title, clearing the glyph column — the
    /// iOS grouped-list look (`.row + .row::before{left:49px}`). = rowHInset + glyph + gap.
    static let rowSeparatorInset: CGFloat = rowHInset + glyphColumn + Space.s12
    /// Leading inset for the section header + footer text (handoff `.sec-hd/.sec-ft{padding:… 16px}`).
    static let headerInset: CGFloat = rowHInset
}
