import SwiftUI
import ParallaxFeatures

/// Previous or next in the list the video belongs to. Beside play on touch, at the start of the chip
/// row on Apple TV.
struct PlayerStepButton: View {
    enum Direction {
        case previous, next
    }

    let direction: Direction
    let button: PlayerTransportButton
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        PlayerRoundButton(systemImage: direction == .previous ? "backward.end.fill" : "forward.end.fill",
                          size: size, hasWideSymbol: true, accessibilityLabel: button.accessibilityLabel, action: action)
            .disabled(!button.isEnabled)
    }
}

#if !os(tvOS)
/// The buttons in the middle of the picture. A video with no list around it shows play alone.
struct PlayerTransport: View {
    let vm: PlayerViewModel
    let controls: PlayerTouchControls
    let metrics: PlayerMetrics

    var body: some View {
        GlassEffectContainer(spacing: Space.s8) {
            HStack(spacing: metrics.transportGap) {
                if let previous = vm.previousButton {
                    PlayerStepButton(direction: .previous, button: previous, size: metrics.transportSkip) {
                        controls.playPrevious()
                    }
                }
                // What was asked for, not what the engine reports: a scrub's own pause, seek and
                // resume would flicker the symbol.
                PlayerRoundButton(systemImage: vm.desiredPlaying ? "pause.fill" : "play.fill", size: metrics.transportPlay,
                                  accessibilityLabel: vm.playPauseButton.accessibilityLabel) { controls.togglePlayPause() }
                if let next = vm.nextButton {
                    PlayerStepButton(direction: .next, button: next, size: metrics.transportSkip) { controls.playNext() }
                }
            }
        }
    }
}
#endif
