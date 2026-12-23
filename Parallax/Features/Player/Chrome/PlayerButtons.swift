import SwiftUI

extension View {
    /// The look of every button over the video: Apple's clear glass, with the dark backing it needs
    /// to be read over a bright picture.
    func playerGlassButton(in shape: ButtonBorderShape, isActive: Bool = false) -> some View {
        buttonStyle(.glass(isActive ? .regular.tint(.playerActiveGlass) : .clear))
            .buttonBorderShape(shape)
            .background(Color.playerGlassDim.opacity(isActive ? 0 : 1), in: shape)
    }
}

/// A round button over the video: Close, rotate, play and pause, previous and next.
struct PlayerRoundButton: View {
    let systemImage: String
    let size: CGFloat
    /// The symbol has a bar or a frame beside its shape: skip, rotate.
    var hasWideSymbol = false
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.playerDisc(size, wideSymbol: hasWideSymbol))
                // Play and pause also change on their own, often while the controls are fading in.
                .contentTransition(.symbolEffect(.replace))
                .animation(.symbolSwap, value: systemImage)
                .frame(width: size - PlayerMetrics.glassInset * 2, height: size - PlayerMetrics.glassInset * 2)
        }
        .playerGlassButton(in: .circle)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// A chip over the video: a capsule when it reads words, a circle when it shows only its symbol.
/// The chips above the bar, the tabs under it, and the buttons of the player's error page.
struct PlayerGlassChip: View {
    let systemImage: String?
    let label: String?
    /// Quieter, after the label.
    var sub: String? = nil
    /// After the words: the chevron of a chip that opens a menu and reads its current choice.
    var trailingSystemImage: String? = nil
    /// The tab is picked, or this is the error page's main button.
    var isActive: Bool = false
    /// The chip's menu stands in its place.
    var isVacated: Bool = false
    /// What the chip already names is still being fetched. It stays live: picking something else
    /// cancels the fetch.
    var isLoading: Bool = false
    /// Goes up when that fetch failed.
    var failureTick: Int = 0
    let metrics: PlayerMetrics
    let accessibilityLabel: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        #if os(tvOS)
        // Kept in place: focus comes back to it as its menu closes.
        button
            .opacity(isVacated ? 0 : 1)
            .accessibilityHidden(isVacated)
        #else
        // Taken away: that is what its container turns into the menu's glass, and a container draws
        // the glass of a view that is only transparent.
        if isVacated {
            button.hidden()
        } else {
            button
        }
        #endif
    }

    private var button: some View {
        Button(action: action) {
            // A lone symbol gets a capsule as wide as it is tall, not a circle: its menu shrinks back
            // into the shape, and a circle has no way to be as tall as a menu.
            content
                .frame(width: label == nil ? metrics.chipHeight - PlayerMetrics.glassInsetX * 2 : nil,
                       height: metrics.chipHeight - PlayerMetrics.glassInset * 2)
        }
        .playerGlassButton(in: .capsule, isActive: isActive)
        // A tab's shelf swaps its cards at once, and a mark that fades in after them reads as lag.
        .animation(nil, value: isActive)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isLoading ? .updatesFrequently : [])
    }

    private var content: some View {
        HStack(spacing: metrics.chipGap) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(metrics.chipSymbolFont)
                    .symbolEffect(.wiggle, value: failureTick)
                    .opacity(isLoading ? 0 : 1)
                    // Over the symbol, so the chip is as wide loading as not.
                    .overlay {
                        ProgressView()
                            .controlSize(metrics.chipSpinnerSize)
                            .opacity(isLoading ? 1 : 0)
                    }
                    .animation(.stateCrossfade, value: isLoading)
            }
            if let label {
                Text(label)
                if let sub { Text(sub).opacity(Dim.secondWord) }
            }
            if let trailingSystemImage {
                Image(systemName: trailingSystemImage).font(metrics.chipArrowFont)
            }
        }
        .font(metrics.labelFont)
        .lineLimit(1)
        #if !os(tvOS)
        // Apple TV colors the words itself: dark in focus, faded when disabled. Here the ink of a
        // white chip has to be set, and a color that is set no longer fades.
        .foregroundStyle(isActive ? Color.playerInk : .onArt)
        .opacity(isEnabled ? 1 : Dim.inactive)
        #endif
    }
}

#if DEBUG
/// Every button over a dark and a bright picture, on the scale of the device it runs on.
private struct PlayerButtonsCatalog: View {
    var body: some View {
        GeometryReader { geo in
            let metrics = PlayerMetrics.forSurface(geo.size)
            VStack(spacing: 0) {
                buttons(metrics).background(LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom))
                buttons(metrics).background(LinearGradient(colors: [.white, .yellow], startPoint: .top, endPoint: .bottom))
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private func buttons(_ metrics: PlayerMetrics) -> some View {
        VStack(alignment: .leading, spacing: Space.s22) {
            HStack(spacing: metrics.chipsGap) {
                PlayerRoundButton(systemImage: "chevron.down", size: metrics.closeSize, accessibilityLabel: "Close") {}
                PlayerRoundButton(systemImage: "backward.end.fill", size: metrics.transportSkip, hasWideSymbol: true,
                                  accessibilityLabel: "Previous") {}
                PlayerRoundButton(systemImage: "pause.fill", size: metrics.transportPlay, accessibilityLabel: "Pause") {}
                PlayerRoundButton(systemImage: "forward.end.fill", size: metrics.transportSkip, hasWideSymbol: true,
                                  accessibilityLabel: "Next") {}
                    .disabled(true)
            }
            // The two in the middle have to be the same width.
            HStack(spacing: metrics.chipRowGap) {
                chip(metrics, "waveform", "English", sub: "5.1")
                chip(metrics, "captions.bubble", "French")
                chip(metrics, "captions.bubble", "French", isLoading: true)
                chip(metrics, "timer", nil)
            }
            HStack(spacing: metrics.chipRowGap) {
                chip(metrics, nil, "Episodes", isActive: true)
                chip(metrics, nil, "Chapters")
                PlayerGlassChip(systemImage: nil, label: "Season 1", trailingSystemImage: "chevron.down",
                                metrics: metrics, accessibilityLabel: "Season 1") {}
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func chip(
        _ metrics: PlayerMetrics, _ symbol: String?, _ label: String?, sub: String? = nil,
        isActive: Bool = false, isLoading: Bool = false
    ) -> some View {
        PlayerGlassChip(systemImage: symbol, label: label, sub: sub, isActive: isActive, isLoading: isLoading,
                        metrics: metrics, accessibilityLabel: label ?? "Speed") {}
    }
}

#Preview("Player buttons") { PlayerButtonsCatalog() }
#endif
