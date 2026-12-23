import SwiftUI

extension View {
    /// Dims content while newer content is fetched for it, then fades the new one in.
    ///
    /// `isRefreshing` is read inside the modifier, so only the dimming follows it and the content
    /// isn't redrawn. Reduce Motion drops the dimming and the fade.
    func staleWhileRevalidate(isRefreshing: @autoclosure @escaping () -> Bool) -> some View {
        modifier(StaleWhileRevalidate(isRefreshing: isRefreshing))
    }
}

private struct StaleWhileRevalidate: ViewModifier {
    let isRefreshing: () -> Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isRefreshing = isRefreshing()
        content
            .opacity(isRefreshing && !reduceMotion ? Dim.inactive : 1)
            // Not on Apple TV: content that takes no input takes no focus, and a refresh would pull
            // the focus off the tile. A fade over focusable content parks it elsewhere too.
            #if !os(tvOS)
            .allowsHitTesting(!isRefreshing)
            .animation(reduceMotion ? nil : .contentSwap, value: isRefreshing)
            #endif
    }
}
