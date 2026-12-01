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

/// Fixed row metrics that can't ride the semantic text styles: tvOS renders those
/// ~1.5× (10-foot UI), so the iOS-tuned check column and badge box clipped their
/// own glyphs there (the "funky" audio badge).
private enum MenuMetrics {
    /// Selected / focused row platter radius, CONCENTRIC with the panel: `Radius.panel` minus
    /// `TrackMenuPanel`'s `Space.s8` content inset. At the first/last row the platter sits in the
    /// panel's rounded corner, so its corner has to curve parallel to the panel's — a smaller radius
    /// balls up a wider gap at the diagonal (the corners look mismatched).
    static let platterRadius = Radius.panel - Space.s8
    /// Dim for a row that can't be picked (a codec the engine has no decoder for). The
    /// `.plain`/quiet button styles don't dim their own label, so the row draws it.
    static let unavailableOpacity: Double = 0.4
    /// Indeterminate spinner size for the check column. tvOS renders the column 34pt for
    /// the 10-foot UI, so the smallest control size would be a speck in it.
    #if os(tvOS)
    static let spinnerControlSize: ControlSize = .regular
    static let checkColumn: CGFloat = 34
    static let badgeRadius: CGFloat = 9
    static let badgePadX: CGFloat = 10
    static let badgePadY: CGFloat = 5
    #else
    static let spinnerControlSize: ControlSize = .small
    static let checkColumn: CGFloat = 22
    static let badgeRadius: CGFloat = 6
    static let badgePadX: CGFloat = 7
    static let badgePadY: CGFloat = 4
    #endif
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
                    // Sized off the column, not `.controlSize(.small)`: tvOS bumps the
                    // column 22→34pt for the 10-foot UI, and a hardcoded small spinner
                    // reads as a speck there — the exact metric drift `MenuMetrics` exists
                    // to prevent.
                    .controlSize(MenuMetrics.spinnerControlSize)
                    // An unlabeled indeterminate ProgressView contributes no text, so the
                    // row's merged VoiceOver label would be byte-identical loading or not.
                    .accessibilityLabel(loadingLabel)
                    .accessibilityAddTraits(.updatesFrequently)
                    .transition(.opacity)
            } else if isSelected {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.label)
                    .transition(.opacity)
            }
        }
        .frame(width: MenuMetrics.checkColumn)
        // Spinner→checkmark is a completion, not a glitch: crossfade it, like every
        // other state change in this row.
        .animation(.default, value: loadingLabel != nil)
    }
}

/// The rows' two text layers: a primary name (who the track is) over an
/// optional detail line (what it's made of) — one vocabulary for audio and
/// subtitles, so the menus can't drift apart again.
private struct MenuRowTitle: View {
    let name: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.label)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.caption)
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
            .font(.caption.weight(.bold))
            .tracking(0.3)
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
                .font(.caption2)
                .foregroundStyle(Color.tertiaryLabel)
            Text(text)
                .font(.caption2)
                .foregroundStyle(Color.tertiaryLabel)
                // Wrap, never truncate: an HStack proposes its ideal width and
                // a Text can answer with one ellipsized line.
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.s14)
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
                    .padding(.vertical, 11)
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
                    .animation(.tvFocusChrome, value: focused)
                    // The selection can move under an open panel (playback crossing into
                    // the next chapter): the fill hands over by crossfade, not a snap.
                    .animation(.default, value: isSelected)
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
/// is one row vocabulary: a check column (the chapter number in the chapter menu), the
/// title over its detail line, and the badges or the chapter's start at the end.
struct TrackMenuRows: View {
    let menu: PlayerMenu
    let onPick: (PlayerMenuRow) -> Void

    var body: some View {
        // The outer `LazyVStack` in `TrackMenuPanel` realizes these rows lazily, so a 30–60 chapter
        // movie defers off-screen rows (no build+measure hang on present).
        ForEach(menu.rows) { row in
            MenuRow(rowID: row.id, isSelected: row.isSelected, isUnavailable: !row.isEnabled,
                    action: { onPick(row) }) {
                HStack(spacing: Space.s12) {
                    if let number = row.number {
                        // The index stands in for the check column: the current chapter's reads
                        // as ink, the rest recede.
                        Text(number)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(row.isSelected ? Color.label : Color.tertiaryLabel)
                            .frame(width: MenuMetrics.checkColumn)
                        // A name the panel can't fit loops instead of truncating
                        // (panel width is the menu system's, not the longest title's).
                        MarqueeText(text: row.title, font: .callout.weight(.semibold), color: Color.label)
                    } else {
                        MenuCheckColumn(isSelected: row.isSelected, loadingLabel: row.loadingLabel)
                        MenuRowTitle(name: row.title, detail: row.detail)
                    }
                    Spacer(minLength: Space.s8)
                    if let time = row.time {
                        Text(time)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.secondaryLabel)
                    }
                    // Direct-play rows stay quiet: a badge marks the exceptional pick.
                    if !row.badges.isEmpty {
                        HStack(spacing: 6) {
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
/// It opens SCROLLED TO `leadingRowID` — the selected track / rate / current chapter
/// pinned to the top of the visible region — instead of at the top of the list. A row near
/// the end resolves to an offset past the end, which the scroll view clamps to its own
/// maximum; no manual math. The seat runs ONCE; a separate re-clamp keeps that maximum
/// honest as the geometry settles under it (both below).
/// Width and height are the presenting panel's to set (`panelWidth`/`panelHeight`), fed by
/// the content-height report.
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
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        ScrollView {
            // No in-panel title: the chip that opened this already names the menu. Just the rows,
            // clipped to `shape` (below) so they scroll cleanly under the panel's rounded corners.
            LazyVStack(alignment: .leading, spacing: 2) {
                content()
            }
            .scrollTargetLayout()
            .padding(.horizontal, Space.s8)
            // The vertical inset is the SCROLL VIEW's margin, not the stack's padding: as
            // padding it scrolls, so `anchor: .top` parked the target row against the panel's
            // bare top edge — its platter corner colliding with the panel's — and a first-row
            // target opened 8pt scrolled down. As a content margin it's a fixed inset the
            // offset can't eat. It's outside the measured content, so add it back below.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                onContentHeightChange($0 + Space.s8 * 2)
            }
        }
        .contentMargins(.vertical, Space.s8, for: .scrollContent)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(shape)
        .glassEffect(.regular, in: shape)
        .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        // The in-panel MenuHeader was removed; name the panel container for VoiceOver so the
        // opened menu still announces which list it is (the opening chip is hidden while open).
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind.accessibilityTitle)
    }
}

// MARK: - Previews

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
    // Mirrors the live panel width (PlayerControlsView.panelWidth): tvOS 320×1.5, iPad 320,
    // iPhone 320×0.8 = 256. Pinned to the iPhone width here — the tightest case, where the
    // audio row's name + detail + "→ AAC" badge has the least room — so the specimen proves
    // the compact phone panel doesn't truncate.
    #if os(tvOS)
    .frame(width: 480)
    #else
    .frame(width: 256)
    #endif
    .background(Color.background)
    .preferredColorScheme(.dark)
}

#Preview("Speed + chapters", traits: .sizeThatFitsLayout) {
    HStack(alignment: .top, spacing: 24) {
        TrackMenuRows(menu: .speed(PlayerViewModel.playbackRates, selected: 1), onPick: { _ in })
            .frame(width: 200)
        TrackMenuRows(menu: .chapters(
            [
                Chapter(index: 0, name: "Opening", start: .seconds(0)),
                Chapter(index: 1, name: "A Chapter Title So Long It Cannot Possibly Fit The Panel",
                        start: .seconds(412)),
                Chapter(index: 2, name: nil, start: .seconds(1815)),
                Chapter(index: 3, name: "Finale", start: .seconds(5403)),
            ],
            current: 1
        ), onPick: { _ in })
        .frame(width: 360)
    }
    .padding()
    .background(Color.background)
    .preferredColorScheme(.dark)
    // Deterministic snapshot: the marquee otherwise loops forever and the
    // preview agent never reaches quiescence (UpdateTimedOutError). This pins
    // the truncation branch; the live loop is a device/simulator check.
    .environment(\.marqueeEnabled, false)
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
