import SwiftUI

/// A one-pixel separator in `Color.separator`, optionally inset on the leading edge so it aligns under
/// a row's title the way iOS grouped lists do. Reads `displayScale` so the line stays a true hairline
/// at every Retina factor (and a crisp 1pt on the 10-foot tvOS canvas).
struct Hairline: View {
    @Environment(\.displayScale) private var displayScale
    var leadingInset: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(Color.separator)
            .frame(height: SettingsMetrics.rowSeparatorHeight(displayScale: displayScale))
            .padding(.leading, leadingInset)
    }
}

/// The explanatory line under a settings section (handoff `.sec-ft` / `.tv-sec-ft`): the "Playback
/// preferences are coming…" / "Clearing won't remove…" footers. Present on every platform per the
/// parity rules — on tvOS it floors at the 23pt legibility minimum (`.rowSubtitle`) rather than the
/// mock's dense 16pt.
struct SettingsSectionFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.rowSubtitle)
            .foregroundStyle(Color.secondaryLabel)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.headerInset)
            .padding(.top, Space.s3)
    }
}

/// One section of the redesigned settings / connect surface, expressed in each platform's native idiom:
///
/// - **iOS / iPadOS:** an inset-grouped card — an optional uppercase header, a rounded `Color.surface`
///   card whose rows are divided by leading-inset hairlines, then an optional explanatory footer. The
///   classic Settings.app inset-grouped list.
/// - **tvOS:** a `Section` of the system `List` that `SettingsScaffold` hosts.
///
/// Rows are supplied as a plain `@ViewBuilder`; `Group(subviews:)` (the public iOS 18 container-subview
/// API) interleaves the hairline separators, so call sites stay a bare list of rows with no separator
/// bookkeeping. Supersedes the previous standalone-pill idiom (gaps, per-row capsules) in favour of the
/// handoff's grouped card.
struct SettingsGroup<Content: View>: View {
    var title: String?
    var footer: String?
    /// Leading inset for the inter-row hairline. Defaults to align under the title past the glyph
    /// column; pass 0 for a flush, edge-to-edge rule (rows with no leading glyph).
    var separatorInset: CGFloat = SettingsMetrics.rowSeparatorInset
    @ViewBuilder var content: Content

    var body: some View {
        #if os(tvOS)
        Section {
            content
        } header: {
            if let title { Text(title) }
        } footer: {
            if let footer { Text(footer) }
        }
        #else
        VStack(alignment: .leading, spacing: Space.s8) {
            if let title {
                Text(title)
                    .font(.sectionHeader)
                    .capsLabel()
                    .foregroundStyle(Color.secondaryLabel)
                    .padding(.horizontal, SettingsMetrics.headerInset)
            }
            card
            if let footer {
                SettingsSectionFooter(footer)
            }
        }
        #endif
    }

    #if !os(tvOS)
    private var card: some View {
        Group(subviews: content) { subviews in
            VStack(spacing: 0) {
                // Keyed by `Subview.id` (persists across updates and reorders), NOT the enumeration
                // offset: an offset key re-identifies every row below a removed one — dropping the
                // toggled-off "unavailable" share in the SMB server detail restated the whole tail,
                // which strands tvOS focus and resets any row-local state. The offset is still read,
                // but only to decide whether a row needs a leading hairline.
                ForEach(Array(subviews.enumerated()), id: \.element.id) { index, subview in
                    if index > 0 {
                        Hairline(leadingInset: separatorInset)
                    }
                    subview
                }
            }
        }
        .modifier(SettingsCardSurface())
    }
    #endif
}

#if !os(tvOS)
private struct SettingsCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color.surface)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}
#endif
