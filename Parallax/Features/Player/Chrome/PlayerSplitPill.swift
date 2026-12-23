import SwiftUI

/// AirPlay and Picture in Picture in one glass pill at the end of the top bar, as the TV app keeps
/// them. iPhone and iPad only; the one the device or the film can't do is left out.
struct PlayerSplitPill: View {
    let metrics: PlayerMetrics
    let airPlayAvailable: Bool
    let pipAvailable: Bool
    let onPiP: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if airPlayAvailable {
                // The system's picker draws nothing here and takes the tap: its own symbol can't be
                // made the size of the one beside it.
                symbol("airplay.video")
                    .accessibilityHidden(true)
                    .overlay {
                        AirPlayRouteButton()
                            .frame(width: metrics.splitPillSegment,
                                   height: max(metrics.splitPillHeight, PlayerMetrics.tapTarget))
                    }
                    .segmentPointer()
            }
            if pipAvailable {
                Button(action: onPiP) {
                    symbol("pip.enter")
                        .padding(.vertical, hitSlop)
                        .contentShape(.rect)
                        .padding(.vertical, -hitSlop)
                }
                .buttonStyle(.plain)
                .segmentPointer()
                .accessibilityLabel("Picture in Picture")
            }
        }
        .glassEffect(.clear.interactive(), in: Capsule())
        .background(Color.playerGlassDim, in: Capsule())
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(metrics.splitPillSymbolFont)
            .foregroundStyle(Color.onArt)
            .frame(width: metrics.splitPillSegment, height: metrics.splitPillHeight)
    }

    private var hitSlop: CGFloat { max(0, (PlayerMetrics.tapTarget - metrics.splitPillHeight) / 2) }
}

private extension View {
    /// How one half of the pill answers a pointer.
    func segmentPointer() -> some View {
        contentShape(.hoverEffect, Capsule()).hoverEffect(.highlight)
    }
}

#if DEBUG
#Preview("Beside Close and a chip") {
    GeometryReader { geo in
        let metrics = PlayerMetrics.forSurface(geo.size)
        HStack(spacing: metrics.topBarGap) {
            PlayerRoundButton(systemImage: "chevron.down", size: metrics.closeSize, accessibilityLabel: "Close") {}
            PlayerSplitPill(metrics: metrics, airPlayAvailable: true, pipAvailable: true) {}
            PlayerGlassChip(systemImage: "waveform", label: "English", metrics: metrics, accessibilityLabel: "Audio") {}
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(LinearGradient(colors: [.teal, .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    .environment(\.colorScheme, .dark)
}
#endif
