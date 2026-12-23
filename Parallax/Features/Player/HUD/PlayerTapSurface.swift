#if !os(tvOS)
import SwiftUI
import ParallaxFeatures

/// The picture itself: a tap shows or hides the controls, a double tap on either side skips.
///
/// One single-tap recognizer, with no delay: every tap-up toggles the controls as it lands, and
/// `PlayerTouchChrome.tap` pairs two into a skip by time and place. A count-of-two recognizer held
/// the second tap back about 0.5s on device, even composed `simultaneously`, and `.exclusively`
/// held back the first.
struct PlayerTapSurface: View {
    let controls: PlayerTouchControls
    let isPad: Bool

    @State private var size = CGSize.zero

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(.rect)
                .gesture(
                    SpatialTapGesture(coordinateSpace: .local)
                        .onEnded { controls.tap(at: $0.location, in: size) }
                )
            // The dome only. The bar under it is the controls' own, shown by the same burst.
            if let flash = controls.shownBurst {
                PlayerSeekFlash(
                    direction: flash.direction, label: flash.label,
                    accessibilityLabel: flash.accessibilityLabel,
                    tapPoint: flash.tapPoint, trigger: flash.trigger,
                    metrics: isPad ? PlayerMetrics(width: max(size.width, size.height)) : .phone
                )
                // Turning around is a new burst: kept, the dome would come in at the old one's
                // point in time instead of rising.
                .id(flash.direction)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .ignoresSafeArea()
    }
}
#endif
