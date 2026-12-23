#if DEBUG && !os(tvOS)
import SwiftUI
import ParallaxFeatures

/// The whole player over a black frame, playing. `bigWidth` forces the iPad's sizes, so one iPhone
/// simulator draws both.
private struct PlayerControlsPreviewHost: View {
    let bigWidth: CGFloat?
    var shelf: PlayerShelfTab? = nil
    var menu: PlayerTrackMenuKind? = nil
    @State private var vm = PlayerViewModel.previewPlaying()
    @State private var controls: PlayerTouchControls?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controls {
                PlayerControlsView(
                    vm: vm,
                    session: nil,
                    controls: controls,
                    pullDragging: false,
                    onDismiss: {},
                    previewBigWidth: bigWidth
                )
            }
        }
        .onAppear {
            let made = PlayerTouchControls.preview(for: vm)
            if let shelf { made.choose(shelf) }
            controls = made
        }
        .environment(\.colorScheme, .dark)
        // Opened once the chips are laid out, as a tap would.
        .task {
            guard let menu else { return }
            try? await Task.sleep(for: .seconds(1))
            controls?.open(menu)
        }
    }
}

#Preview("HUD — phone") { PlayerControlsPreviewHost(bigWidth: nil) }
#Preview("HUD — big (iPad)") { PlayerControlsPreviewHost(bigWidth: 1180) }
#Preview("HUD — big (iPad), Chapters open", traits: .fixedLayout(width: 1180, height: 820)) {
    PlayerControlsPreviewHost(bigWidth: 1180, shelf: .chapters)
}
#Preview("HUD — phone landscape, Speed menu open", traits: .fixedLayout(width: 852, height: 393)) {
    PlayerControlsPreviewHost(bigWidth: nil, menu: .speed)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, .compact)
}
#Preview("HUD — phone landscape, Chapters open", traits: .fixedLayout(width: 852, height: 393)) {
    PlayerControlsPreviewHost(bigWidth: nil, shelf: .chapters)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, .compact)
}

// iPhone render checks at the phone's true portrait (~393pt) and landscape (~852pt) widths,
// both with the iPhone-only rotate control in the top bar.
#Preview("HUD — phone portrait", traits: .fixedLayout(width: 393, height: 852)) {
    // `.fixedLayout` canvases don't derive a size class from their aspect, so inject the
    // ones the rotate button reads (iPhone portrait == compact × regular → offers landscape).
    PlayerControlsPreviewHost(bigWidth: nil)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, .regular)
}
#Preview("HUD — phone landscape", traits: .fixedLayout(width: 852, height: 393)) {
    // iPhone landscape == `.compact` → the rotate button offers portrait.
    PlayerControlsPreviewHost(bigWidth: nil)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, .compact)
}
#endif
