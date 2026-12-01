import SwiftUI
import ParallaxFeatures

/// One share row in a share picker list: a leading `SelectionCircle` + drive glyph + name + optional
/// comment. Shared by the connect-flow share selector (`SMBShareSelectionView`) and the per-server
/// settings toggle list (`FileServerSettingsView`) — both are share-name pickers with an identical
/// visual + interaction contract, so they render through ONE component instead of drifting copies
/// (they previously diverged on hit-shape, focus treatment, and accessibility).
///
/// Follows the canonical grouped-settings-row focus recipe: `tvFocusListRow()` on the label (the
/// contained white focus platter, content inverts to ink) paired with `tvListRowButton()` on the
/// button — the SAME pairing `SettingsListRow`/`SettingsRowLabel` use. A separate `.buttonStyle(.plain)`
/// is deliberately omitted: an inner `.plain` defeats `tvListRowButton()`'s tvOS style, so on Apple TV
/// the row would focus with the bare system box instead of the platter.
struct ShareSelectionRow: View {
    let row: ShareRow
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: Space.s12) {
                SelectionCircle(state: row.isSelected ? .on : .off)

                HStack(spacing: Space.s12) {
                    Image(systemName: row.isUnavailable ? "externaldrive.badge.xmark" : "externaldrive")
                        // 18 is the iOS size; `glyphSize` steps it up to the 10-foot scale on tvOS
                        // so the drive glyph keeps pace with the platform-scaled row text.
                        .font(.system(size: SettingsMetrics.glyphSize(18), weight: .medium))
                        .foregroundStyle(Color.secondaryLabel)
                        .frame(width: SettingsListRow.glyphColumnWidth, alignment: .center)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.name)
                            .font(.rowBody)
                            .foregroundStyle(row.isUnavailable ? Color.secondaryLabel : Color.label)
                            .lineLimit(1)
                        if let subtitle = row.subtitle {
                            Text(subtitle)
                                .font(.rowSubtitle)
                                .foregroundStyle(Color.secondaryLabel)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: Space.s12)
                }
            }
            .padding(.horizontal, SettingsMetrics.rowHInset)
            .padding(.vertical, Space.s12)
            .frame(minHeight: SettingsListRow.rowMinHeight, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .tvFocusListRow()
        }
        .tvListRowButton()
        .accessibilityValue(row.accessibilityValue)
    }
}

#if DEBUG
#Preview("Share selection rows · states", traits: .fixedLayout(width: 540, height: 620)) {
    ScrollView {
        VStack(spacing: Space.s18) {
            // Footer mirrors FileServerSettingsView.sharesFooter's unavailable-present variant, so the
            // render shows the full combined state: live rows + an unavailable row + the recovery hint.
            SettingsGroup(
                title: "Shares",
                footer: "Choose which shares on this server appear as libraries in Parallax. Turn off an unavailable share to remove its library."
            ) {
                ShareSelectionRow(row: ShareRow(name: "Media", subtitle: "Movies & TV", isSelected: true, isUnavailable: false)) {}
                ShareSelectionRow(row: ShareRow(name: "Backups", subtitle: nil, isSelected: false, isUnavailable: false)) {}
                ShareSelectionRow(row: ShareRow(name: "Photos", subtitle: "Family photos", isSelected: true, isUnavailable: false)) {}
                // Enabled but gone server-side: the un-removable-tab recovery row.
                ShareSelectionRow(row: ShareRow(name: "OldArchive", subtitle: "Unavailable on server", isSelected: true, isUnavailable: true)) {}
            }
        }
        .padding(Space.s18)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .screenFloor()
}
#endif
