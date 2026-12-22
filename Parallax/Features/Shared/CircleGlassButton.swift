import SwiftUI

/// Icon-only circular action button over hero/detail artwork (Favorite, Watched, …).
/// iPhone/iPad: INTERACTIVE LIQUID GLASS disc + white glyph (owner directive 2026-08-10,
/// amending the flat-disc rule for the hero action row — the glass rim keeps the control
/// visible on white artwork, where the flat `onArtFill` fill washed out). On tvOS the flat
/// disc stays and inverts to the HIG white platter + ink glyph on focus (with the
/// `tvChipButton()` lift) — device-tuned, untouched. The active state is a glyph-level cue —
/// callers pass the filled symbol variant.
struct CircleGlassButton: View {
    let systemImage: String
    let accessibilityLabel: String
    /// Drops the resting disc fill + hairline so the control reads as a bare glyph until focus,
    /// then lights up to the SAME white focus platter as the standard variant. For lightweight
    /// pager affordances (the tvOS hero carousel's "next" chevron) that shouldn't sit as a solid
    /// peer of Favorite at rest. Keep it tvOS-only at the call site: iOS never focuses, so a bare
    /// glyph would simply never gain its platter.
    var bareUntilFocused: Bool = false
    let action: () -> Void

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        // `Button { action() }` (not `action:` directly) — the stored closure trips the preview
        // thunk's isolation inference (see PrimaryPlayButton).
        Button {
            action()
        } label: {
            TVFocusReader { focused in
                let d = ActionRow.controlHeight(idiom)
                // Glyph size is a token (`ActionRow.glyphFont`): iOS matches the Play pill's
                // `.headline`; tvOS pins a smaller explicit size — see the token's doc.
                Image(systemName: systemImage)
                    .font(ActionRow.glyphFont)
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(focused ? Color.playerInk : .onArt)
                    .frame(width: d, height: d)
                    #if os(tvOS)
                    .flatControlFill(
                        focused: focused,
                        rest: bareUntilFocused ? .clear : .onArtFill,
                        hairline: bareUntilFocused ? nil : .onArtBorder,
                        in: Circle()
                    )
                    #else
                    // Glass ON THE LABEL (the button style stays `.plain` via `tvChipButton()`)
                    // so the disc diameter token remains the single geometry source — see
                    // PrimaryPlayButton. Tinted with the SAME fixed dark `onArtFill` the flat
                    // disc used: untinted clear glass re-colored itself from the artwork behind
                    // it (owner-rejected) — the tint pins the disc to one face while the glass
                    // rim keeps it visible on white artwork.
                    // (`bareUntilFocused` is a tvOS-only concept — iOS never focuses.)
                    .glassEffect(.regular.tint(Color.onArtFill).interactive(), in: Circle())
                    // Dark-pinned like the Play pill: unpinned glass resolves the LIGHT variant
                    // by day and the disc jumps ~mid-gray (render-measured) — the theme-flip the
                    // fixed `onArtFill` tint exists to prevent.
                    .environment(\.colorScheme, .dark)
                    #endif
            }
        }
        // Owns the button style (tvOS lift / `.plain` on iOS) — never pair an inner `.buttonStyle`.
        .tvChipButton()
        #if !os(tvOS)
        // Optical overshoot: a circle reads smaller than the flat-edged pill at equal height.
        .scaleEffect(Scale.discBesidePill)
        #endif
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

#Preview("Action row · over artwork") {
    ZStack {
        LinearGradient(
            colors: [Color(red: 0.93, green: 0.86, blue: 0.72),
                     Color(red: 0.30, green: 0.42, blue: 0.58)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
        VStack(spacing: Space.s30) {
            HStack(spacing: ActionRow.gap) {
                PrimaryPlayButton(title: "Play", fillWidth: false) {}
                CircleGlassButton(systemImage: "heart", accessibilityLabel: "Favorite") {}
                CircleGlassButton(systemImage: "checkmark.circle", accessibilityLabel: "Watched") {}
            }
            // Active states — filled-glyph on-state.
            HStack(spacing: ActionRow.gap) {
                CircleGlassButton(systemImage: "heart.fill", accessibilityLabel: "Favorited") {}
                CircleGlassButton(systemImage: "checkmark.circle.fill", accessibilityLabel: "Watched") {}
            }
        }
        .environment(\.appIdiom, .regular)
    }
}

#Preview("CircleGlassButton · bright artwork") {
    ZStack {
        LinearGradient(
            colors: [Color(red: 0.95, green: 0.92, blue: 0.85),
                     Color(red: 0.78, green: 0.82, blue: 0.90)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
        HStack(spacing: ActionRow.gap) {
            CircleGlassButton(systemImage: "heart", accessibilityLabel: "Favorite") {}
            CircleGlassButton(systemImage: "heart.fill", accessibilityLabel: "Favorite") {}
        }
        .environment(\.appIdiom, .compact)
    }
    .preferredColorScheme(.light)
}
