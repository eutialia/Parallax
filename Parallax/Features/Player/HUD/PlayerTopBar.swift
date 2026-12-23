import SwiftUI
import ParallaxFeatures

/// Close, the title, the AirPlay and Picture in Picture pill, and rotate. Apple TV shows the title
/// alone: the remote's Back closes, and the rest doesn't exist there.
struct PlayerTopBar: View {
    let vm: PlayerViewModel
    let metrics: PlayerMetrics
    /// An upright iPhone: too narrow for the title to share the buttons' row, with empty black
    /// under it, so the title gets a row of its own and may take a second line.
    let isNarrow: Bool
    #if !os(tvOS)
    let controls: PlayerTouchControls
    let onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.topBarGap) {
            HStack(spacing: metrics.topBarGap) {
                #if !os(tvOS)
                PlayerRoundButton(systemImage: "chevron.down", size: metrics.closeSize,
                                  accessibilityLabel: "Close", action: onDismiss)
                #endif
                if !isNarrow { title }
                Spacer(minLength: metrics.topBarSpacerMin)
                #if !os(tvOS)
                if vm.isVideoAirPlayAvailable || vm.isPiPAvailable {
                    PlayerSplitPill(metrics: metrics, airPlayAvailable: vm.isVideoAirPlayAvailable,
                                    pipAvailable: vm.isPiPAvailable) { controls.startPiP() }
                }
                rotateButton
                #endif
            }
            if isNarrow { title }
        }
    }

    private var title: some View {
        let isPhone = metrics.deviceClass == .phone
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text(vm.title)
                .font(.playerTitle(bigScreenSize: isPhone ? nil : metrics.titleSize))
                .foregroundStyle(Color.onArt)
                .lineLimit(isNarrow ? LineLimit.title : 1)
            if let context = vm.titleContext {
                HStack(spacing: 0) {
                    Text(context.series)
                    if let season = context.seasonSuffix {
                        Text(season).fixedSize()
                    }
                }
                .font(.playerTitleContext(bigScreenSize: isPhone ? nil : metrics.labelSize))
                .foregroundStyle(Color.playerSecondary)
                .lineLimit(1)
                .accessibilityElement(children: .combine)
            }
        }
    }

    #if !os(tvOS)
    /// Forces the other way up when the system's rotation lock is on, or on a whim. iPhone
    /// only, and not on the iPhone Duo's open inner display, which plays fine any way up.
    @ViewBuilder
    private var rotateButton: some View {
        let isRegularCanvas = horizontalSizeClass == .regular && verticalSizeClass == .regular
        if metrics.deviceClass == .phone, !isRegularCanvas {
            let toLandscape = verticalSizeClass == .regular
            PlayerRoundButton(
                systemImage: toLandscape ? "rectangle.landscape.rotate" : "rectangle.portrait.rotate",
                size: metrics.splitPillHeight, hasWideSymbol: true,
                accessibilityLabel: toLandscape ? "Rotate to Landscape" : "Rotate to Portrait"
            ) {
                controls.reveal()
                // `.landscapeLeft` puts the Dynamic Island on the right: the names go by the home
                // button's side. One side, not `.landscape`: under a rotation lock UIKit has no
                // physical side to prefer, and its own pick put the island on the left.
                OrientationController.shared.rotatePlayer(to: toLandscape ? .landscapeLeft : .portrait)
            }
        }
    }
    #endif
}
