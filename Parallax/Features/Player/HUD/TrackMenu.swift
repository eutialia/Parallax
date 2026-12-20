import SwiftUI
import ParallaxPlayback
import ParallaxCore
import ParallaxFeatures

// MARK: - tvOS row-focus plumbing

#if os(tvOS)
extension EnvironmentValues {
    /// The presenting panel's row-focus binding, threaded through the environment so
    /// every `MenuRow` can register against it without carrying a parameter. The panel
    /// drives it PROGRAMMATICALLY to land first focus on the SELECTED row (the system
    /// menus' behavior): `prefersDefaultFocus` was a no-op here — it only applies when
    /// no view has focus, and opening a panel RELOCATES focus (the chip just disabled),
    /// which left first focus wherever the engine's geometry put it.
    @Entry var trackMenuRowFocus: FocusState<PlayerMenuRow.ID?>.Binding? = nil
}
#endif

/// Binds a row to the panel's focus state under its key; inert on touch platforms
/// (no focus engine in the inline panel).
private struct TrackMenuRowFocus: ViewModifier {
    let key: PlayerMenuRow.ID
    #if os(tvOS)
    @Environment(\.trackMenuRowFocus) private var binding
    #endif

    func body(content: Content) -> some View {
        #if os(tvOS)
        if let binding {
            content.focused(binding, equals: key)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Row metrics per platform, drawn near the size of the chip a menu opens from. tvOS has no
/// Dynamic Type and its semantic text styles run ~1.5× (10-foot UI), so its sizes are fixed;
/// touch uses the semantic styles a step under the system menu's.
private enum MenuMetrics {
    /// Selected / focused row platter radius, CONCENTRIC with the panel: `Radius.panel` minus
    /// `TrackMenuPanel`'s `Space.s8` content inset. At the first/last row the platter sits in the
    /// panel's rounded corner, so its corner has to curve parallel to the panel's — a smaller radius
    /// balls up a wider gap at the diagonal (the corners look mismatched).
    static let platterRadius = Radius.panel - Space.s8
    /// Dim for a row that can't be picked (a codec the engine has no decoder for). The
    /// `.plain`/quiet button styles don't dim their own label, so the row draws it.
    static let unavailableOpacity: Double = 0.4
    static let rowPadY: CGFloat = 11
    static let rowStackSpacing: CGFloat = 2
    static let titleLineSpacing: CGFloat = 2
    static let badgeGap: CGFloat = 6
    static let badgeTracking: CGFloat = 0.3
    #if os(tvOS)
    static let spinnerControlSize: ControlSize = .small
    static let checkColumn: CGFloat = 26
    static let badgeRadius: CGFloat = Radius.badge
    static let badgePadX: CGFloat = Space.s8
    static let badgePadY: CGFloat = 4
    static var titleUIFont: UIFont { .systemFont(ofSize: 24, weight: .semibold) }
    static var detailUIFont: UIFont { .systemFont(ofSize: 20, weight: .regular) }
    static var badgeUIFont: UIFont { .systemFont(ofSize: 19, weight: .bold) }
    static let titleFont = Font.player(24, weight: .semibold)
    static let detailFont = Font.player(20)
    static let checkFont = Font.player(22, weight: .bold)
    static let badgeFont = Font.player(19, weight: .bold)
    static let footnoteFont = Font.player(18)
    #else
    static let spinnerControlSize: ControlSize = .small
    static let checkColumn: CGFloat = 20
    static let badgeRadius: CGFloat = 5
    static let badgePadX: CGFloat = 6
    static let badgePadY: CGFloat = Space.s3
    static var titleUIFont: UIFont { preferredUIFont(for: .footnote, weight: .semibold) }
    static var detailUIFont: UIFont { preferredUIFont(for: .caption2, weight: .regular) }
    static var badgeUIFont: UIFont { preferredUIFont(for: .caption2, weight: .bold) }
    static let titleFont = Font.footnote.weight(.semibold)
    static let detailFont = Font.caption2
    static let checkFont = Font.footnote.weight(.bold)
    static let badgeFont = Font.caption2.weight(.bold)
    static let footnoteFont = Font.caption2

    private static func preferredUIFont(for style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style)
        let descriptor = base.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }
    #endif
}

/// Content-adaptive width for `TrackMenuPanel`: measures every row synchronously before frame 1
/// so `LazyVStack` never widens mid-scroll and the corner-bloom starts at its final geometry.
enum TrackMenuPanelWidth {
    /// Pure clamp over measured row width: never narrower than the opening chip (or a readable
    /// footnote floor when footnotes are present), and never wider than the cap or available HUD span.
    nonisolated static func clamped(
        natural: CGFloat,
        chipWidth: CGFloat,
        hasFootnotes: Bool,
        minWidth: CGFloat,
        footnoteMinWidth: CGFloat,
        maxWidth: CGFloat,
        availableWidth: CGFloat
    ) -> CGFloat {
        let floor = max(hasFootnotes ? footnoteMinWidth : minWidth, chipWidth)
        let ceiling = min(maxWidth, max(availableWidth, minWidth))
        return min(max(natural, floor), ceiling)
    }

    @MainActor
    static func width(
        for menu: PlayerMenu,
        chipWidth: CGFloat,
        availableWidth: CGFloat,
        isPad: Bool
    ) -> CGFloat {
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: MenuMetrics.titleUIFont]
        let detailAttrs: [NSAttributedString.Key: Any] = [.font: MenuMetrics.detailUIFont]
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: MenuMetrics.badgeUIFont,
            .kern: MenuMetrics.badgeTracking,
        ]
        // Panel outer inset + row horizontal padding + check column + check→title gap.
        let leadingChrome = Space.s8 * 2 + Space.s12 * 2 + MenuMetrics.checkColumn + Space.s12
        let natural = menu.rows.reduce(CGFloat(0)) { widest, row in
            let titleW = (row.title as NSString).size(withAttributes: titleAttrs).width
            let detailW = row.detail.map { ($0 as NSString).size(withAttributes: detailAttrs).width } ?? 0
            let textW = max(titleW, detailW)
            let trailingW: CGFloat
            if row.badges.isEmpty {
                // Optical breathing room past the text so short labels never kiss the right edge.
                trailingW = Space.s8
            } else {
                let badgesW = row.badges.reduce(CGFloat(0)) { total, badge in
                    total + (badge as NSString).size(withAttributes: badgeAttrs).width + MenuMetrics.badgePadX * 2
                } + MenuMetrics.badgeGap * CGFloat(max(row.badges.count - 1, 0))
                // Matches `HStack(spacing: Space.s12)` around `Spacer(minLength: Space.s8)`.
                trailingW = Space.s12 * 2 + Space.s8 + badgesW
            }
            return max(widest, (leadingChrome + textW + trailingW).rounded(.up))
        }

        #if os(tvOS)
        let minWidth: CGFloat = 156
        let footnoteMinWidth: CGFloat = 320
        let maxWidth: CGFloat = 400
        #else
        let minWidth: CGFloat = isPad ? 116 : 112
        let footnoteMinWidth: CGFloat = isPad ? 240 : 220
        let maxWidth: CGFloat = isPad ? 300 : 256
        #endif
        return clamped(
            natural: natural,
            chipWidth: chipWidth,
            hasFootnotes: !menu.footnotes.isEmpty,
            minWidth: minWidth,
            footnoteMinWidth: footnoteMinWidth,
            maxWidth: maxWidth,
            availableWidth: availableWidth
        )
    }
}

// MARK: - Private primitives

private struct MenuCheckColumn: View {
    let isSelected: Bool
    /// What VoiceOver hears while the row's sidecar is fetched: the column spins instead of
    /// ticking. A cold embedded Jellyfin stream is extracted server-side on first request,
    /// which can take seconds.
    var loadingLabel: String? = nil

    var body: some View {
        ZStack {
            if let loadingLabel {
                ProgressView()
                    .controlSize(MenuMetrics.spinnerControlSize)
                    // An unlabeled indeterminate ProgressView contributes no text, so the
                    // row's merged VoiceOver label would be byte-identical loading or not.
                    .accessibilityLabel(loadingLabel)
                    .accessibilityAddTraits(.updatesFrequently)
                    .transition(.opacity)
            } else if isSelected {
                Image(systemName: "checkmark")
                    .font(MenuMetrics.checkFont)
                    .foregroundStyle(Color.label)
                    .transition(.opacity)
            }
        }
        .frame(width: MenuMetrics.checkColumn)
        // Spinner→checkmark is a completion, not a glitch: crossfade it, like every
        // other state change in this row.
        .animation(.playerStateCrossfade, value: loadingLabel != nil)
    }
}

/// The rows' two text layers: a primary name (who the track is) over an
/// optional detail line (what it's made of) — one vocabulary for audio and
/// subtitles, so the menus can't drift apart again.
private struct MenuRowTitle: View {
    let name: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: MenuMetrics.titleLineSpacing) {
            Text(name)
                .font(MenuMetrics.titleFont)
                .foregroundStyle(Color.label)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(MenuMetrics.detailFont)
                    .foregroundStyle(Color.secondaryLabel)
                    .lineLimit(1)
            }
        }
    }
}

/// Trailing attribute badge — reserved for facts that bear on the CHOICE
/// (Forced, SDH, "→ AAC" transcode cost), never for codec/format detail, which
/// belongs on the detail line.
private struct MenuMiniBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(MenuMetrics.badgeFont)
            .tracking(MenuMetrics.badgeTracking)
            .foregroundStyle(Color.label)
            .padding(.horizontal, MenuMetrics.badgePadX)
            .padding(.vertical, MenuMetrics.badgePadY)
            .background(Color.playerTrackBadgeFill, in: RoundedRectangle(cornerRadius: MenuMetrics.badgeRadius,
                                                                         style: .continuous))
    }
}

private struct MenuFootnote: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: Space.s8) {
            Image(systemName: "bolt.fill")
                .font(MenuMetrics.footnoteFont)
                .foregroundStyle(Color.secondaryLabel)
            Text(text)
                .font(MenuMetrics.footnoteFont)
                .foregroundStyle(Color.secondaryLabel)
                // Wrap across the full inner width without competing against a Spacer.
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.s12)
        .padding(.top, Space.s8)
    }
}

private struct MenuRow<Trailing: View>: View {
    /// The row's one identity: the panel's scroll target (`.id` below, under its
    /// `scrollTargetLayout`) AND — on tvOS — its focus key, what the panel assigns to land
    /// first focus here and what `defaultFocus` seeds (observed on device: that evaluation
    /// happens on the panel's first appearance and doesn't re-target afterwards).
    let rowID: PlayerMenuRow.ID
    let isSelected: Bool
    /// The row is shown but can't be picked. On tvOS this also drops it out of the focus
    /// order, which is the honest 10-foot equivalent of a greyed-out row.
    var isUnavailable: Bool = false
    let action: () -> Void
    @ViewBuilder let content: () -> Trailing

    var body: some View {
        Button(action: action) {
            // tvOS HIG focus contract: the focused row inverts to an opaque white platter.
            // Flipping the row's colorScheme to .light does the content inversion for free —
            // every token inside (label / secondaryLabel / fill) already defines its light
            // value, so checkmarks and badges turn ink-on-white without per-view branches.
            // iOS never focuses, so it keeps the dark-pinned palette from `TrackMenuPanel`.
            TVFocusReader { focused in
                content()
                    .padding(.horizontal, Space.s12)
                    .padding(.vertical, MenuMetrics.rowPadY)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Platter as a fading layer (not a style swap, which snaps): it sits
                    // nearer than the selection fill so the crossfade runs over it.
                    .background(
                        RoundedRectangle(cornerRadius: MenuMetrics.platterRadius, style: .continuous)
                            .fill(.white)
                            .opacity(focused ? 1 : 0)
                    )
                    .background(
                        RoundedRectangle(cornerRadius: MenuMetrics.platterRadius, style: .continuous)
                            .fill(isSelected ? Color.playerTrackSelectionFill : .clear)
                    )
                    .environment(\.colorScheme, focused ? .light : .dark)
                    .contentShape(.rect)
                    .opacity(isUnavailable ? MenuMetrics.unavailableOpacity : 1)
                    .animation(.tvFocusChrome(focused), value: focused)
                    // The selection can move under an open panel (a track switch landing):
                    // the fill hands over by crossfade, not a snap.
                    .animation(.playerStateCrossfade, value: isSelected)
            }
        }
        .tvMenuRowButton()
        .disabled(isUnavailable)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // Outermost, past the focus modifier: `TrackMenuRowFocus` wraps the row in an
        // `if let binding` branch, and an `.id` applied inside that branch is attached to
        // whichever arm the branch produced — the scroll target has to sit on the row the
        // `scrollTargetLayout` actually sees.
        .modifier(TrackMenuRowFocus(key: rowID))
        .id(rowID)
    }
}

// MARK: - Rows

/// A track menu's rows and footnotes, as `PlayerViewModel.menu(_:)` lists them. Every menu
/// is one row vocabulary: a check column, the title over its detail line, and the badges at
/// the end.
struct TrackMenuRows: View {
    let menu: PlayerMenu
    let onPick: (PlayerMenuRow) -> Void

    var body: some View {
        ForEach(menu.rows) { row in
            MenuRow(rowID: row.id, isSelected: row.isSelected, isUnavailable: !row.isEnabled,
                    action: { onPick(row) }) {
                HStack(spacing: Space.s12) {
                    MenuCheckColumn(isSelected: row.isSelected, loadingLabel: row.loadingLabel)
                    MenuRowTitle(name: row.title, detail: row.detail)
                    // Direct-play rows stay quiet: a badge marks the exceptional pick.
                    if !row.badges.isEmpty {
                        Spacer(minLength: Space.s8)
                        HStack(spacing: MenuMetrics.badgeGap) {
                            ForEach(row.badges, id: \.self) { MenuMiniBadge(text: $0) }
                        }
                    }
                }
            }
        }
        ForEach(menu.footnotes, id: \.self) { MenuFootnote(text: $0) }
    }
}

// MARK: - Panel chrome

/// The scrollable Liquid Glass panel every track menu is presented in (same `.regular`
/// glass + white hairline as the chips), dark-pinned so the design tokens resolve to the
/// immersive palette.
///
/// It opens SCROLLED TO `leadingRowID` — the selected track or rate
/// pinned to the top of the visible region — instead of at the top of the list. A row near
/// the end resolves to an offset past the end, which the scroll view clamps to its own
/// maximum; no manual math. The seat runs ONCE; a separate re-clamp keeps that maximum
/// honest as the geometry settles under it (both below).
/// Width and height are the presenting panel's to set (`TrackMenuPanelWidth` / `panelHeight`),
/// fed by the content-height report.
struct TrackMenuPanel<Content: View>: View {
    let kind: PlayerTrackMenuKind
    /// The row seated flush against the panel's top edge. On tvOS this is also the row
    /// first focus lands on (`PlayerControlsView.panelSeatRowID`) — scroll and focus have
    /// to aim at the same row, or the engine's reveal drags the offset off the seat.
    let leadingRowID: PlayerMenuRow.ID?
    let onContentHeightChange: (CGFloat) -> Void
    /// Called from the seating task, in the SAME turn as the `scrollTo` above it — not
    /// after the scroll has been applied, which nothing here can observe. tvOS lands first
    /// focus from this: the focus write targets the row the seat just scrolled to, so the
    /// focus engine's own reveal has nothing left to do. Two independent `.task`s (one per
    /// concern) would race with no defined order, and focusing a row the scroll hasn't
    /// seated yet drags the offset back. That the two agree is `panelSeatRowID`'s job, and
    /// it holds for every kind including audio. Fires ONCE per panel — see `didSeat`.
    var onSeated: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content
    @State private var position = ScrollPosition(idType: PlayerMenuRow.ID.self)
    /// The scroll view has a laid-out viewport, so `scrollTo(id:)` has something to resolve
    /// the target row against. A Bool, not the height: the seat wants ONE trigger, not one
    /// per re-measurement.
    @State private var viewportReady = false
    /// The seat is a one-shot. Latched rather than shaped as `.onAppear` because its
    /// trigger is the first non-zero layout, which lands after the view appears.
    @State private var didSeat = false

    var body: some View {
        // Clip the scroll viewport concentric with the panel, inside the uniform `Space.s8`
        // frame: scrolled-off rows disappear cleanly inside the inner frame instead of traveling
        // through the outer Liquid Glass top/bottom refraction bevel (`y = 0...6pt`), while seated
        // first/last rows still sit flush with `MenuMetrics.platterRadius` concentricity.
        let contentClip = RoundedRectangle(cornerRadius: MenuMetrics.platterRadius, style: .continuous)
        ScrollView {
            // No in-panel title: the chip that opened this already names the menu.
            LazyVStack(alignment: .leading, spacing: MenuMetrics.rowStackSpacing) {
                content()
            }
            .scrollTargetLayout()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                onContentHeightChange($0 + Space.s8 * 2)
            }
        }
        .scrollPosition($position, anchor: .top)
        // The panel has a laid-out viewport for the seat below to resolve against.
        .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { viewportReady = $0 }
        // RE-CLAMP, never re-anchor. `PlayerControlsView.panelHeight` serves a
        // 320pt placeholder until the kind's content measurement lands, so on a kind's
        // FIRST open this panel's viewport GROWS after the seat (later opens read the kept
        // measurement; on tvOS the controls unmount with the HUD, so every summon is a
        // first open). A taller viewport LOWERS the maximum offset under an offset already
        // taken: the list hangs lifted, top row clipped and a blank band under the last
        // one. The system's own adjustment is not enough — it re-clamps a growing container
        // but leaves the bottom `contentMargins` out of the maximum, so a measured 8pt of
        // the strand survives it (see the "viewport grows after seat" preview), and on tvOS
        // there is no scroll gesture to shake it out.
        //
        // So compute the bound from the geometry rather than depending on a `scrollTo`
        // round trip to clamp it: `contentInsets` are OUTSIDE `contentSize` (doc: adding
        // them to the content size gives the total scrollable space) and `contentOffset` is
        // in that inset-inclusive space (doc: it "may extend before zero ... when the
        // content insets ... are non-zero"), so the last reachable offset is
        // `contentSize + bottom inset − containerSize`. A top-rested or in-range offset is
        // never touched — only an offset STRANDED above that maximum snaps down to it, so
        // this can never re-anchor: wherever the user scrolled to stays put.
        //
        // The maximum has a FLOOR: content shorter than the viewport has nothing to scroll,
        // and the resting offset there is `−contentInsets.top` (the top margin sits before
        // zero). Without the `max`, the raw formula goes further negative than that resting
        // offset — the 264pt speed list in a 320pt panel computes −48 against a −8 rest — and
        // every short menu's first layout issued a `scrollTo` it didn't need. Harmless (the
        // scroll view clamps) but a lie about the bound, so clamp it here.
        //
        // Only a SHRINKING offset range can strand an offset, hence the guard — and it
        // reads geometry, not the offset, so an iOS rubber-band mid-drag is never fought.
        //
        // Seat-then-clamp is the same answer as seating against the settled geometry:
        // seating `rowTop` against the 320 placeholder and clamping at 840 gives
        // `min(rowTop, content − 840)`, which is what seating against 840 resolves to. The
        // seat rule (selected row at top, else list bottom pinned) holds by construction.
        .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
            guard new.containerSize.height > old.containerSize.height
                    || new.contentSize.height < old.contentSize.height else { return }
            let maxY = max(-new.contentInsets.top,
                           new.contentSize.height + new.contentInsets.bottom - new.containerSize.height)
            guard new.contentOffset.y > maxY else { return }
            position.scrollTo(y: maxY)
        }
        // Seeding `ScrollPosition(id:anchor:)` in `init` renders at the top of the list and
        // stays there — the lazy stack hasn't realized the target row when the scroll view
        // takes its first offset, so the position has nothing to resolve against. Scrolling
        // from a task (after that first layout) is what actually lands it, and it still
        // beats the first frame the user sees: the panel grows in from the chip's corner.
        .task(id: viewportReady) {
            guard viewportReady, !didSeat else { return }
            if let leadingRowID { position.scrollTo(id: leadingRowID, anchor: .top) }
            didSeat = true
            onSeated?()
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        // tvOS `ScrollView` defaults to unclipped (`clipsToBounds = false`) so focus effects can
        // lift out; rows here use the in-bounds white platter (`TVQuietButtonStyle`), so clip
        // explicitly so scrolled-past rows disappear cleanly inside the panel's concentric inset.
        .scrollClipDisabled(false)
        .scrollEdgeEffectHidden(true, for: .all)
        .clipShape(contentClip)
        .padding(Space.s8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        // The in-panel MenuHeader was removed; name the panel container for VoiceOver so the
        // opened menu still announces which list it is (the opening chip is hidden while open).
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind.accessibilityTitle)
    }
}

/// The menu's glass, apart from its rows: it grows out of the chip while the rows stay laid out
/// at the menu's full size.
struct TrackMenuSurface: View {
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Color.clear
            .glassEffect(.regular, in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
            .environment(\.colorScheme, .dark)
    }
}

/// Places the menu in the HUD and grows it out of the chip it replaces. The glass runs from the
/// chip's frame and capsule to the menu's frame and corners; the rows are laid out once, at the
/// menu's full size and final place, and the glass uncovers them. Scaling the menu instead would
/// squash its rows and corners by a ratio that changes with every label and list.
struct TrackMenuGrowth: ViewModifier, Animatable {
    /// 0 is the chip, 1 the open menu.
    var progress: CGFloat
    let chip: CGRect
    let menu: CGRect
    let reduceMotion: Bool

    /// The share of the growth, next to the chip, over which the glass itself fades: the chip's
    /// own glass is a different material, and the two swap under this fade.
    private static let glassFade: CGFloat = 0.25

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let growth = reduceMotion ? 1 : progress
        let frame = CGRect(
            x: chip.minX + (menu.minX - chip.minX) * growth,
            y: chip.minY + (menu.minY - chip.minY) * growth,
            width: chip.width + (menu.width - chip.width) * growth,
            height: chip.height + (menu.height - chip.height) * growth
        )
        let radius = chip.height / 2 + (Radius.panel - chip.height / 2) * growth
        ZStack(alignment: .topLeading) {
            TrackMenuSurface(radius: radius)
                .frame(width: frame.width, height: frame.height)
                .padding(.leading, frame.minX)
                .padding(.top, frame.minY)
            content
                .frame(width: menu.width, height: menu.height)
                // Real layout placement instead of `.offset`: keeping the layout origin away from
                // `y = 0` prevents `ScrollView` from bleeding into the top safe-area inset on tvOS.
                .padding(.leading, menu.minX)
                .padding(.top, menu.minY)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .opacity(reduceMotion ? 1 : min(max(progress, 0), 1))
                .clipShape(GrowingFrame(frame: frame, radius: radius))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(min(max(reduceMotion ? progress : progress / Self.glassFade, 0), 1))
    }

    private struct GrowingFrame: Shape {
        let frame: CGRect
        let radius: CGFloat

        func path(in _: CGRect) -> Path {
            Path(roundedRect: frame, cornerRadius: radius, style: .continuous)
        }
    }
}

// MARK: - Previews

/// The growth frozen at four stages, left to right: the chip's capsule, a quarter, half, and the
/// open menu. The red outline is the chip's frame; every stage keeps that bottom-left corner, and
/// the rows never change size, only how much of them the glass uncovers.
#Preview("Menu growth · stages", traits: .fixedLayout(width: 1000, height: 400)) {
    HStack(spacing: 0) {
        ForEach([0, 0.25, 0.5, 1], id: \.self) { progress in
            let chip = CGRect(x: 20, y: 340, width: 110, height: 34)
            TrackMenuPanel(kind: .speed, leadingRowID: .rate(1), onContentHeightChange: { _ in }) {
                TrackMenuRows(menu: .speed(PlayerViewModel.playbackRates, selected: 1), onPick: { _ in })
            }
            .modifier(TrackMenuGrowth(progress: progress, chip: chip,
                                      menu: CGRect(x: 20, y: 74, width: 200, height: 300),
                                      reduceMotion: false))
            .overlay(alignment: .topLeading) {
                Capsule().stroke(.red, lineWidth: 1)
                    .frame(width: chip.width, height: chip.height)
                    .padding(.leading, chip.minX)
                    .padding(.top, chip.minY)
            }
        }
    }
    .background(LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom))
    .preferredColorScheme(.dark)
}

#Preview("Audio + subtitles", traits: .sizeThatFitsLayout) {
    VStack(spacing: 24) {
        TrackMenuRows(menu: .audio(
            [
                AudioTrack(
                    id: .jellyfinStream(1),
                    displayName: "English",
                    languageCode: "eng",
                    detailLabel: "TrueHD · 7.1",
                    isTranscode: true,
                    transcodeTarget: "AAC"
                ),
                AudioTrack(
                    id: .jellyfinStream(2),
                    displayName: "English",
                    languageCode: "eng",
                    detailLabel: "AAC · Stereo",
                    isTranscode: false,
                    transcodeTarget: nil
                ),
                AudioTrack(
                    id: .jellyfinStream(3),
                    displayName: "Director's Commentary",
                    languageCode: "eng",
                    detailLabel: "Dolby Digital · 5.1",
                    isTranscode: false,
                    transcodeTarget: nil
                ),
                // The undecodable case: shown, dimmed, unpickable, and it says why.
                AudioTrack(
                    id: .avKitOption(4),
                    displayName: "Japanese",
                    languageCode: "jpn",
                    detailLabel: "TrueHD · 7.1",
                    isUnsupported: true
                ),
            ],
            selected: .jellyfinStream(1)
        ), onPick: { _ in })
        TrackMenuRows(menu: .subtitles(
            [
                SubtitleTrack(
                    id: .jellyfinStream(4),
                    displayName: "English",
                    languageCode: "eng",
                    isForced: false,
                    detailLabel: "SRT · External",
                    isExternal: true,
                    isSDH: true
                ),
                SubtitleTrack(
                    id: .jellyfinStream(5),
                    displayName: "Spanish",
                    languageCode: "spa",
                    isForced: true,
                    detailLabel: "ASS · Embedded",
                    isExternal: false,
                    isSDH: false
                ),
                SubtitleTrack(
                    id: .jellyfinStream(6),
                    displayName: "German",
                    languageCode: "deu",
                    isForced: false,
                    detailLabel: "PGS",
                    isExternal: false,
                    isSDH: false,
                    isBurnedIn: true
                ),
            ],
            selected: .jellyfinStream(4),
            loading: nil
        ), onPick: { _ in })
    }
    .padding()
    // Pinned to the max width cap (`TrackMenuPanelWidth`: tvOS 400, iPad 300, iPhone 256 —
    // phone here is the tightest case where name + detail + "→ AAC" has the least room).
    #if os(tvOS)
    .frame(width: 400)
    #else
    .frame(width: 256)
    #endif
    .background(Color.background)
    .preferredColorScheme(.dark)
}

#Preview("Speed", traits: .sizeThatFitsLayout) {
    TrackMenuRows(menu: .speed(PlayerViewModel.playbackRates, selected: 1), onPick: { _ in })
        .frame(width: 200)
        .padding()
        .background(Color.background)
        .preferredColorScheme(.dark)
}

/// The real panel at a height that forces overflow: confirms there is no in-panel title, the
/// first row sits under the rounded top with its inset intact, and the bottom clip shows.
#Preview("Track panel · no header", traits: .sizeThatFitsLayout) {
    TrackMenuPanel(kind: .audio,
                   leadingRowID: .track(.jellyfinStream(1)),
                   onContentHeightChange: { _ in }) {
        TrackMenuRows(menu: .audio(
            [
                AudioTrack(id: .jellyfinStream(1), displayName: "English", languageCode: "eng",
                           detailLabel: "TrueHD · 7.1", isTranscode: true, transcodeTarget: "AAC"),
                AudioTrack(id: .jellyfinStream(2), displayName: "English", languageCode: "eng",
                           detailLabel: "AAC · Stereo", isTranscode: false, transcodeTarget: nil),
                AudioTrack(id: .jellyfinStream(3), displayName: "Commentary", languageCode: "eng",
                           detailLabel: "AC3 · 5.1", isTranscode: false, transcodeTarget: nil),
            ],
            selected: .jellyfinStream(1)
        ), onPick: { _ in })
    }
    .frame(width: 320, height: 200)
    .background { TrackMenuSurface(radius: Radius.panel) }
    .padding(40)
    .background(Color.background)
    .preferredColorScheme(.dark)
}

/// 30 tracks — deeper than any panel is tall — so the opening scroll position is visible
/// rather than inferred. Shared by the two panel-position specimens below.
private func previewSubtitleTracks() -> [SubtitleTrack] {
    (0..<30).map {
        SubtitleTrack(id: .jellyfinStream($0),
                      displayName: String(format: "Track %02d", $0),
                      languageCode: "eng",
                      isForced: false)
    }
}

/// The seat fix, in pixels: the panel must open with the SELECTED row flush against its
/// top edge, not at the top of the list. Track 10 of 30 is deep enough that a top-scrolled
/// panel can't be mistaken for a seated one, and far enough from the end that seating it
/// at the top doesn't hit the clamp (that case is the next preview — at this panel height
/// anything past Track 18 clamps instead).
#Preview("Subtitle panel · selected at top", traits: .sizeThatFitsLayout) {
    TrackMenuPanel(kind: .subtitles,
                   leadingRowID: .track(.jellyfinStream(10)),
                   onContentHeightChange: { _ in }) {
        TrackMenuRows(menu: .subtitles(previewSubtitleTracks(), selected: .jellyfinStream(10), loading: nil), onPick: { _ in })
    }
    .frame(width: 256, height: 520)
    .background { TrackMenuSurface(radius: Radius.panel) }
    .padding(40)
    .background(Color.background)
    .preferredColorScheme(.dark)
}

/// The clamp half: a selection close enough to the end that seating it at the top would
/// scroll past the content. The scroll view's own clamp wins — the list bottom is pinned,
/// with no empty space under the last row.
#Preview("Subtitle panel · clamped to bottom", traits: .sizeThatFitsLayout) {
    TrackMenuPanel(kind: .subtitles,
                   leadingRowID: .track(.jellyfinStream(28)),
                   onContentHeightChange: { _ in }) {
        TrackMenuRows(menu: .subtitles(previewSubtitleTracks(), selected: .jellyfinStream(28), loading: nil), onPick: { _ in })
    }
    .frame(width: 256, height: 520)
    .background { TrackMenuSurface(radius: Radius.panel) }
    .padding(40)
    .background(Color.background)
    .preferredColorScheme(.dark)
}

/// The regression guard: a list shorter than the panel must not shift at all, even with a
/// non-first row targeted. Content smaller than the container has nowhere to scroll, so 2.0×
/// sits where it always did — last row, bottom of the stack.
#Preview("Speed panel · short list", traits: .sizeThatFitsLayout) {
    TrackMenuPanel(kind: .speed,
                   leadingRowID: .rate(2.0),
                   onContentHeightChange: { _ in }) {
        TrackMenuRows(menu: .speed(PlayerViewModel.playbackRates, selected: 2), onPick: { _ in })
    }
    .frame(width: 160, height: 520)
    .background { TrackMenuSurface(radius: Radius.panel) }
    .padding(40)
    .background(Color.background)
    .preferredColorScheme(.dark)
}

/// The zero-offset case, which the old scrolling `Space.s8` padding broke: targeting the
/// FIRST row of an overflowing list must leave the panel at rest, with the full 8pt inset
/// above the Off platter. When the inset scrolled, `anchor: .top` pulled the row up to the
/// panel's bare edge and the list opened 8pt down from its own start.
#Preview("Subtitle panel · Off selected, overflowing", traits: .sizeThatFitsLayout) {
    TrackMenuPanel(kind: .subtitles,
                   leadingRowID: .subtitlesOff,
                   onContentHeightChange: { _ in }) {
        TrackMenuRows(menu: .subtitles(previewSubtitleTracks(), selected: nil, loading: nil), onPick: { _ in })
    }
    .frame(width: 256, height: 520)
    .background { TrackMenuSurface(radius: Radius.panel) }
    .padding(40)
    .background(Color.background)
    .preferredColorScheme(.dark)
}

/// The re-clamp in pixels. Every specimen above pins a FIXED viewport, which is the one shape the
/// live panel never has: `PlayerControlsView.panelHeight` serves a 320pt placeholder until
/// the kind's content measurement lands, then grows to the cap. An offset resolved against
/// the placeholder is past the taller panel's maximum, and the list hangs lifted — the top
/// row clipped by the panel edge, a blank band under the last one.
///
/// The host reproduces that ordering with no timer to race the snapshot: the height it
/// grows TO is the panel's own content report (the real `panelHeight` input), and it
/// applies it one turn after `onSeated` — the hop is what makes the seat provably resolve
/// against 320 first, since a same-turn write coalesces into the seat's own update and the
/// scroll then resolves against the final height (which is why this had to be measured,
/// not reasoned about).
///
/// The strand it leaves is exactly the panel's bottom content margin, 8pt: iOS re-clamps a
/// growing container itself but doesn't count `contentMargins` in the maximum. Small, and
/// visible — Track 18 loses its glyph tops to the panel's top edge. With the re-clamp the
/// Track 28 platter lands at 466.8pt on this canvas, the same as the fixed-viewport control
/// above ("clamped to bottom"); without it, 458.8pt.
private struct GrowingViewportPanelPreview: View {
    /// The row the panel seats on, and the selection it belongs to — the two cases that
    /// have to survive the growth: an offset AT the maximum, and one resting at the top.
    let leadingRowID: PlayerMenuRow.ID
    var selectedID: TrackID? = nil
    /// The panel's measured content height — what `panelContentHeights` holds live.
    @State private var content: CGFloat?
    /// The seat has run, so the viewport may now settle to its real height.
    @State private var seated = false

    /// The live panel height. Overlaid on the panel below so a snapshot taken before the
    /// growth reads an obvious "320pt" instead of passing as a clean specimen.
    private var height: CGFloat { seated ? min(content ?? 320, 520) : 320 }

    var body: some View {
        TrackMenuPanel(kind: .subtitles,
                       leadingRowID: leadingRowID,
                       onContentHeightChange: { content = $0 },
                       onSeated: { Task { seated = true } }) {
            TrackMenuRows(menu: .subtitles(previewSubtitleTracks(), selected: selectedID, loading: nil), onPick: { _ in })
        }
        .frame(width: 256, height: height)
        .background { TrackMenuSurface(radius: Radius.panel) }
        // Trailing corner and yellow on purpose: the platter measurements scan a LEFT
        // column, and `render-ruler.py`'s rules are pure red — the label is in neither.
        .overlay(alignment: .bottomTrailing) {
            Text("\(Int(height))pt")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.yellow)
                .padding(4)
        }
    }
}

#Preview("Subtitle panel · viewport grows after seat",
         traits: .fixedLayout(width: 336, height: 600)) {
    GrowingViewportPanelPreview(leadingRowID: .track(.jellyfinStream(28)),
                                selectedID: .jellyfinStream(28))
        .padding(40)
        .background(Color.background)
        .preferredColorScheme(.dark)
}

/// The other half of the growth case: an offset RESTING at the top (Off selected, so the
/// seat resolves to the negative top-inset offset) must come through the growth untouched.
/// It is the re-clamp's no-op proof — the Off platter still sits at the panel's 8pt inset
/// after the viewport grows, exactly where the fixed-viewport "Off selected, overflowing"
/// specimen puts it.
#Preview("Subtitle panel · viewport grows after seat, Off",
         traits: .fixedLayout(width: 336, height: 600)) {
    GrowingViewportPanelPreview(leadingRowID: .subtitlesOff)
        .padding(40)
        .background(Color.background)
        .preferredColorScheme(.dark)
}
