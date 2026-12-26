import SwiftUI
import ParallaxFeatures

/// The buttons over a hero's artwork: Play, then round ones.
///
/// Dark in both themes, because they sit on a picture and not on the page.
struct HeroActions<Buttons: View>: View {
    @ViewBuilder let buttons: () -> Buttons

    @Namespace private var row

    var body: some View {
        HStack(spacing: Space.s16) { buttons() }
            .buttonBorderShape(.capsule)
            .controlSize(.heroAction)
            .font(.actionLabel)
            .environment(\.colorScheme, .dark)
            // Past this the widest label no longer fits a phone with two buttons beside it.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.heroActionRow, row)
            .tvFocusScope(row)
            .tvFocusSection()
    }
}

/// Where a page opens on Apple TV. Never put it behind an `if` or disable it: focus would open on
/// the button beside it and stay there.
struct HeroPlayButton: View {
    let title: String
    /// The longest `title` can get here, so the button keeps its width as the words change.
    let longestTitle: String
    let action: () -> Void

    @Environment(\.heroActionRow) private var row

    var body: some View {
        Button { action() } label: {
            ZStack {
                Label(longestTitle, systemImage: "play.fill").hidden()
                Label(title, systemImage: "play.fill").contentTransition(.opacity)
            }
            #if os(tvOS)
            .padding(.horizontal, Space.s30)
            #else
            .foregroundStyle(Color.buttonLabel)
            #endif
        }
        #if os(tvOS)
        .buttonStyle(HeroFocusStyle(outline: .capsule))
        #else
        // Glass, like the round buttons beside it.
        .buttonStyle(.glassProminent)
        .tint(Color.platter)
        #endif
        .tvPrefersDefaultFocus(in: row)
    }
}

#if os(tvOS)
/// Solid white and lifted in focus, over any picture. In focus the system's own buttons turn to
/// glass, which takes the picture's color, and `.card` grows over the button beside it.
private struct HeroFocusStyle<Outline: Shape>: ButtonStyle {
    let outline: Outline
    /// What it is made of without focus. Play has none, and stays white.
    var rest: Glass?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        TVFocusReader { isFocused in
            let glass = isFocused ? nil : rest
            let isLifted = isFocused && !configuration.isPressed
            configuration.label
                .foregroundStyle(glass == nil ? Color.playerInk : Color.onArt)
                .frame(minWidth: HeroMetrics.tvActionHeight, minHeight: HeroMetrics.tvActionHeight)
                .background {
                    outline.fill(Color.platter)
                        .dropShadow(.focusLift.opacity(isLifted ? 1 : 0))
                        .opacity(glass == nil ? 1 : 0)
                }
                .glassEffect(glass ?? .identity, in: outline)
                .scaleEffect(isLifted && !reduceMotion ? Scale.focusLift : 1)
                .animation(.tvFocusChrome(isFocused), value: isFocused)
                .animation(configuration.isPressed ? .tilePressResponse : .tilePressRelease, value: configuration.isPressed)
        }
    }
}
#endif

/// A round button that turns something on or off for the title: favorite, watched.
struct HeroToggleButton: View {
    let toggle: ItemToggle
    let action: () -> Void

    var body: some View {
        HeroRoundButton(title: toggle.accessibilityLabel, systemImage: toggle.systemImage, rest: .onArt, action: action)
            .accessibilityAddTraits(toggle.isSelected ? .isSelected : [])
            // A checkmark symbol adds the trait by itself.
            .accessibilityRemoveTraits(toggle.isSelected ? [] : .isSelected)
    }
}

#if os(tvOS)
/// The next title in the Home hero. Nothing but its arrow until it has focus.
struct HeroNextButton: View {
    let action: () -> Void

    var body: some View {
        HeroRoundButton(
            title: HomeViewModel.heroNextPageLabel, systemImage: "chevron.right",
            rest: .identity, action: action
        )
    }
}
#endif

private struct HeroRoundButton: View {
    let title: String
    let systemImage: String
    /// What it is made of without focus.
    let rest: Glass
    let action: () -> Void

    var body: some View {
        Button { action() } label: {
            Label {
                Text(title)
            } icon: {
                // The circle is as big as its symbol, and the symbols differ.
                Image(systemName: "circle.fill").hidden().overlay {
                    Image(systemName: systemImage).contentTransition(.symbolEffect(.replace))
                }
            }
        }
        .labelStyle(.iconOnly)
        #if os(tvOS)
        .buttonStyle(HeroFocusStyle(outline: .circle, rest: rest))
        #else
        .buttonStyle(.glass(rest))
        .buttonBorderShape(.circle)
        #endif
    }
}

private extension Glass {
    /// Clear glass takes the artwork's color and disappears into a bright picture.
    static let onArt = Glass.regular.tint(Color.onArtFill)
}

private extension EnvironmentValues {
    @Entry var heroActionRow: Namespace.ID? = nil
}

#if DEBUG
private struct HeroActionsCatalog: View {
    private let artwork: [[Color]] = [
        [Color(red: 0.95, green: 0.92, blue: 0.85), Color(red: 0.78, green: 0.82, blue: 0.90)],
        [Color(red: 0.16, green: 0.10, blue: 0.28), Color(red: 0.46, green: 0.20, blue: 0.30)],
    ]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(artwork, id: \.self) { colors in
                VStack(alignment: .leading, spacing: Space.s22) {
                    row(title: "Play", longest: "Resume", isOn: false)
                    row(title: "Resume S3 E1", longest: "Resume S99 E99", isOn: true)
                    row(title: "Play", longest: "Resume", isOn: false).skeletonStandIn(in: Capsule())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .ignoresSafeArea()
    }

    private func row(title: String, longest: String, isOn: Bool) -> some View {
        HeroActions {
            HeroPlayButton(title: title, longestTitle: longest) {}
            HeroToggleButton(toggle: .favorite(isOn)) {}
            HeroToggleButton(toggle: .played(isOn)) {}
            #if os(tvOS)
            HeroNextButton {}
            #endif
        }
    }
}

#Preview("Hero buttons", arguments: [ColorScheme.dark, .light]) { scheme in
    HeroActionsCatalog()
        #if !os(tvOS)
        .tint(Color.label)
        #endif
        .preferredColorScheme(scheme)
}
#endif
