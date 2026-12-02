import SwiftUI

/// Trailing affordance on a grouped settings row.
enum SettingsRowAccessory: Equatable {
    /// Navigation chevron (drill-in).
    case chevron
    /// "Soon" placeholder badge — a non-interactive, dimmed row.
    case soon
    /// A trailing checkmark — a selected/included row (the Visible Libraries toggles).
    case checkmark
    case none

    /// For the label of a `NavigationLink`. A tvOS list draws the link's chevron itself.
    static var link: SettingsRowAccessory {
        #if os(tvOS)
        .none
        #else
        .chevron
        #endif
    }
}

/// One row of the inset-grouped settings/connect surface, drawn FLAT — the rounded card and the
/// inter-row hairlines come from the enclosing `SettingsGroup`, so a row paints no background of its
/// own (the previous standalone-pill idiom is gone). Leading glyph column + title (optional 2-line
/// subtitle) + optional trailing value + accessory. On tvOS it is the label of a system list row, so
/// the focus platter and its inversion are the system's.
struct SettingsRowLabel: View {
    var systemImage: String? = nil
    /// A custom template asset for the leading glyph (e.g. the Jellyfin mark), used in place of an
    /// SF Symbol when set. Tinted like the symbol, so a monochrome template is expected.
    var image: String? = nil
    /// Leading glyph point size. Plain rows ~18; the 2-line server row passes a larger value.
    var iconSize: CGFloat = 18
    var title: String
    var subtitle: String? = nil
    var value: String? = nil
    /// The value is a hint for an empty field, drawn dimmer than something the user entered.
    var valueIsPlaceholder: Bool = false
    var accessory: SettingsRowAccessory = .none
    var isDestructive: Bool = false
    /// Accent label (the "Add Server" row): the primary ink, emphasised — not a separate hue (the app's
    /// no-accent rule), just heavier weight in `Color.label`.
    var isAccent: Bool = false

    private var titleColor: Color {
        if isDestructive { return Color.destructive }
        // "Soon" rows read as unavailable via a dimmer TITLE, not a whole-row `.opacity` (which
        // double-dimmed the already-quiet SoonBadge/glyph). Destructive still wins if ever combined.
        if accessory == .soon { return Color.secondaryLabel }
        return Color.label
    }

    #if os(tvOS)
    private var tvTitleStyle: AnyShapeStyle {
        if isDestructive { return AnyShapeStyle(Color.destructive) }
        return accessory == .soon ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    }
    #endif

    var body: some View {
        #if os(tvOS)
        // A system list row: the list owns the height, insets, platter and focused colors.
        // One line, as in the system's Settings: what iOS writes under the title sits at the
        // trailing edge.
        HStack(spacing: Space.s14) {
            Text(title)
                .foregroundStyle(tvTitleStyle)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: Space.s14)
            if let trailing = value ?? subtitle {
                Text(trailing)
                    .foregroundStyle(valueIsPlaceholder ? .tertiary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            accessoryView
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(accessory == .checkmark ? .isSelected : [])
        #else
        HStack(spacing: Space.s12) {
            leadingGlyph
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(subtitle == nil ? .rowBody : .rowTitle)
                    .fontWeight(isAccent ? .semibold : nil)
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.rowSubtitle)
                        .foregroundStyle(Color.secondaryLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: Space.s12)
            if let value {
                Text(value)
                    .font(.rowValue)
                    .foregroundStyle(Color.secondaryLabel)
                    .lineLimit(1)
            }
            accessoryView
        }
        .padding(.horizontal, SettingsMetrics.rowHInset)
        .padding(.vertical, Space.s12)
        .frame(minHeight: SettingsListRow.rowMinHeight, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        // Read title + subtitle + value + accessory as ONE VoiceOver element rather than separate stops.
        .accessibilityElement(children: .combine)
        // The checkmark is only a glyph; the trait is what tells VoiceOver the row is the chosen one.
        .accessibilityAddTraits(accessory == .checkmark ? .isSelected : [])
        #endif
    }

    #if !os(tvOS)
    @ViewBuilder
    private var leadingGlyph: some View {
        // `iconSize` is the iOS point size; `glyphSize` applies the tvOS 10-foot step-up so the
        // glyph keeps pace with the platform-scaled row text (see SettingsMetrics.glyphSize).
        Group {
            if let image {
                TemplateGlyph(name: image, size: SettingsMetrics.glyphSize(iconSize))
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: SettingsMetrics.glyphSize(iconSize), weight: .medium))
            }
        }
        .foregroundStyle(isDestructive ? Color.destructive : Color.secondaryLabel)
        .frame(width: SettingsListRow.glyphColumnWidth, alignment: .center)
    }

    #endif

    @ViewBuilder
    private var accessoryView: some View {
        switch accessory {
        case .chevron:
            Image(systemName: "chevron.right")
                #if os(tvOS)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tertiary)
                #else
                .font(.rowSubtitle.weight(.semibold))
                .foregroundStyle(Color.tertiaryLabel)
                #endif
        case .soon:
            SoonBadge()
        case .checkmark:
            Image(systemName: "checkmark")
                #if os(tvOS)
                .fontWeight(.semibold)
                #else
                .font(.rowBody.weight(.semibold))
                .foregroundStyle(Color.label)
                #endif
        case .none:
            EmptyView()
        }
    }
}

/// A grouped settings row: an action row (a `Button`, quiet so only the row's own focus platter shows)
/// or a static info row (no button). For a navigation row, use `SettingsRowLabel` as a `NavigationLink`
/// label + `.tvListRowButton()`.
struct SettingsListRow: View {
    /// Leading glyph column width — the title's left edge sits one of these past the row inset, on every
    /// row, so titles align down a card regardless of glyph. Shares ONE constant with
    /// `SettingsMetrics.glyphColumn` (which the hairline inset is derived from) so the glyph column and
    /// the separator start can't drift.
    static let glyphColumnWidth: CGFloat = SettingsMetrics.glyphColumn
    /// Row floor. iOS clamps a single-line row UP to the natural height of a two-line (title+subtitle)
    /// row so every row in a card reads one height; tvOS is taller for the 10-foot type.
    static var rowMinHeight: CGFloat {
        #if os(tvOS)
        64
        #else
        48
        #endif
    }

    var systemImage: String? = nil
    var image: String? = nil
    var iconSize: CGFloat = 18
    var title: String
    var subtitle: String? = nil
    var value: String? = nil
    var valueIsPlaceholder: Bool = false
    var accessory: SettingsRowAccessory = .none
    var isAccent: Bool = false
    var role: ButtonRole? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        if let action {
            Button(role: role, action: action) { label }
                .tvListRowButton()
        } else {
            label
        }
    }

    private var label: some View {
        SettingsRowLabel(
            systemImage: systemImage,
            image: image,
            iconSize: iconSize,
            title: title,
            subtitle: subtitle,
            value: value,
            valueIsPlaceholder: valueIsPlaceholder,
            accessory: accessory,
            isDestructive: role == .destructive,
            isAccent: isAccent
        )
    }
}

extension SettingsRowLabel {
    /// tvOS rows are one line, with no room for a server's address.
    static func serverSubtitle(full: String, short: String) -> String {
        #if os(tvOS)
        short
        #else
        full
        #endif
    }
}

extension Font {
    /// A settings row's trailing value (`jellyfin.example.lan`, `4 of 6`, `7.7 MB`). iOS keeps the
    /// handoff's ~15pt; tvOS floors at the readable 10-foot scale.
    static var rowValue: Font {
        #if os(tvOS)
        .system(size: 25, weight: .regular)
        #else
        .subheadline
        #endif
    }
}
