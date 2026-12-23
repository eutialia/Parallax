import SwiftUI

/// The hero foreground column — the content skeleton both the Home carousel and the
/// movie/series detail header build: an optional eyebrow capsule, the title/logo, a subtitle
/// slot (overview/meta line on Home, the metadata badge row on detail), and an action row.
///
/// Centralizes the column's vertical rhythm (`Space.s12`) so the three call sites can't drift. It does NOT place itself in the
/// readable column or size the band — that's `heroForegroundPlacement` (applied by `HeroBand`)
/// and `heroBandFrame`. Content only; chrome lives one layer out.
struct HeroForeground<Title: View, Subtitle: View, Actions: View>: View {
    /// Uppercase kicker (FEATURED / CONTINUE WATCHING …) rendered as a capsule — Home only; `nil`
    /// on detail headers, which lead with the title.
    let eyebrow: String?
    /// Title/logo treatment — built by the caller so each side picks its own `Scale`. Generic over
    /// the view rather than pinned to `HeroTitle` so `DetailLoadingSkeleton` can hang a stub in the
    /// same slot and inherit this column's rhythm instead of re-rolling it; the three
    /// shipping call sites still pass a `HeroTitle` and infer it.
    let title: Title
    /// When set (Home carousel), crossfades only the non-focusable header copy (`eyebrow`,
    /// `title`, `subtitle`) when the page changes while keeping `HeroForeground` and its action
    /// row mounted at a stable identity — preserving Liquid Glass on iOS/iPadOS, keeping tvOS
    /// focus pinned, and avoiding in-place `InterpolatedDisplayList<ResolvedStyledText>` morphs.
    var copyIdentity: AnyHashable? = nil
    /// Overview blurb / metadata line (Home) or the `DetailHeroMetadataRow` badge strip (detail).
    /// `@MainActor`: the slot builds view content on the main actor (and may touch main-actor VM
    /// state, e.g. `DetailMetadata`) — function types don't inherit the view's default isolation.
    @ViewBuilder var subtitle: @MainActor () -> Subtitle
    /// What `HeroActions` holds: Play, then the round buttons.
    @ViewBuilder var actions: @MainActor () -> Actions

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            if let copyIdentity {
                // ZStack keeps incoming and outgoing copy overlapped in one slot above the
                // anchored action row instead of stacking two VStack siblings mid-crossfade.
                ZStack(alignment: .bottomLeading) {
                    copyBlock
                        .id(copyIdentity)
                        .transition(.opacity)
                }
            } else {
                copyBlock
            }
            HeroActions(buttons: actions)
                .padding(.top, Space.s8)
        }
        // Cap the column so the title/actions never climb arbitrarily up the band; the fixed rows
        // hold their height and the subtitle absorbs the remainder.
        .frame(maxHeight: HeroMetrics.foregroundMaxHeight(idiom: idiom), alignment: .bottom)
    }

    private var copyBlock: some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            if let eyebrow {
                HeroEyebrowLabel(text: eyebrow)
                    .fixedSize(horizontal: false, vertical: true)
            }
            title
                .fixedSize(horizontal: false, vertical: true)
            // The ONLY flexible row: the overview slot shrinks its line count to fill whatever
            // height is left under `foregroundMaxHeight` (see `AdaptiveHeroOverview`). The metadata
            // badge row (detail) is short and just fits.
            subtitle()
        }
    }
}

/// The Home hero's eyebrow capsule (renders a `HeroEyebrow` kind's text). Detail headers omit it
/// (they lead with the title), so this stays a tiny standalone view the Home call site feeds into
/// `HeroForeground.eyebrow`.
struct HeroEyebrowLabel: View {
    let text: String

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        Text(text)
            .heroEyebrowType()
            .foregroundStyle(Color.onArt)
            // `.caption` auto-ramps 12→25pt on tvOS; the capsule padding ramps with it or the
            // stroke crowds the text.
            .padding(.horizontal, idiom == .tv ? Space.s16 : Space.s12)
            .padding(.vertical, idiom == .tv ? Space.s8 : Space.s3)
            .background(Color.onArtFill, in: Capsule())
            .overlay(Capsule().hairline(.onArtBorder))
    }
}

extension View {
    /// Places a hero foreground column in the readable region: capped width, leading-aligned,
    /// horizontal safe-area inset + bottom inset per idiom. Applied by `HeroBand` to its
    /// `foreground` slot so the Home carousel and the detail header inset identically — the one
    /// source for the geometry the two used to re-roll (and where Home double-applied the width).
    func heroForegroundPlacement(idiom: AppIdiom) -> some View {
        self
            .frame(maxWidth: HeroMetrics.contentMaxWidth(idiom: idiom), alignment: .leading)
            .safeAreaPadding(.horizontal, HeroMetrics.foregroundHorizontalInset(idiom: idiom))
            .padding(.bottom, HeroMetrics.foregroundBottomInset(idiom: idiom))
    }
}
