import SwiftUI

/// A single glass pill holding the AirPlay + PiP glyphs, at the trailing end of the top
/// bar on iPad and iPhone, where the TV app keeps them. One continuous surface, no
/// divider, like the TV app's accessory pill: glyphs float in shared air (centered in
/// equal segments, so the middle gap is 2× the end padding — ends tight, middle
/// generous). The AirPlay glyph is OUR symbol with an invisible `AVRoutePickerView`
/// on top for the tap (see `AirPlayRouteButton`); the picker's own
/// chrome can't be size-matched to `pip.enter` and boxed the segment in. Either
/// segment is omitted if its capability is absent. As tall as the Close disc; each segment
/// still takes a 44pt tap.
struct PlayerSplitPill: View {
    let metrics: PlayerMetrics
    let airPlayAvailable: Bool
    let pipAvailable: Bool
    let onPiP: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if airPlayAvailable {
                Image(systemName: "airplay.video")
                    .font(.system(size: metrics.splitPillIcon, weight: .semibold))
                    .foregroundStyle(.white)
                    .accessibilityHidden(true)   // the picker carries the a11y element
                    .frame(width: metrics.splitPillSegment, height: metrics.splitPillHeight)
                    // Overlay gives the UIKit picker its own full 44pt-tall bounds without
                    // growing the drawn pill or letting a shorter parent clip UIKit touches.
                    .overlay {
                        AirPlayRouteButton()
                            .frame(width: metrics.splitPillSegment,
                                   height: max(metrics.splitPillHeight, PlayerMetrics.tapTarget))
                    }
                    #if !os(tvOS)
                    .contentShape(.hoverEffect, Capsule())
                    .hoverEffect(.highlight)
                    #endif
            }
            if pipAvailable {
                Button(action: onPiP) {
                    Image(systemName: "pip.enter")
                        .font(.system(size: metrics.splitPillIcon, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: metrics.splitPillSegment, height: metrics.splitPillHeight)
                        // The 44pt HIG tap minimum without growing the pill, as the chips do.
                        .padding(.vertical, hitSlop)
                        .contentShape(Rectangle())
                        .padding(.vertical, -hitSlop)
                }
                .tvChipButton()
                #if !os(tvOS)
                .contentShape(.hoverEffect, Capsule())
                .hoverEffect(.highlight)
                #endif
                .accessibilityLabel("Picture in Picture")
            }
        }
        // No clip: it would cut the segments' tap targets back to the drawn height.
        .playerGlassSurface(in: Capsule())
    }

    private var hitSlop: CGFloat { max(0, (PlayerMetrics.tapTarget - metrics.splitPillHeight) / 2) }
}

#Preview {
    ZStack {
        LinearGradient(colors: [.teal, .black], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
        PlayerSplitPill(metrics: .tv, airPlayAvailable: true, pipAvailable: true) {}
    }
    .frame(width: 400, height: 220)
    .environment(\.colorScheme, .dark)
}

// (A one-shot "Chip chrome bisect" preview lived here during the rim investigation;
// it was retired once the chip adopted glass-outside-Button — its replica rows were
// frozen copies of the chip's internals, and its own comment warned the stacked
// variants were backdrop-confounded. The row-parity preview below is the keeper.)

// Diagnostic: on big screens the split pill and chips share one height
// (`closeSize == chipHeight`), baseline-level glyphs, and one gap rhythm.
#Preview("Chip + pill height parity") {
    ZStack {
        LinearGradient(colors: [.teal, .black], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
        HStack(spacing: PlayerMetrics.tv.chipsGap) {
            PlayerGlassChip(systemImage: "waveform", label: "English", sub: "5.1",
                            metrics: .tv, accessibilityLabel: "Audio") {}
            PlayerSplitPill(metrics: .tv, airPlayAvailable: true, pipAvailable: true) {}
        }
    }
    .frame(width: 820, height: 260)
    .environment(\.colorScheme, .dark)
}
