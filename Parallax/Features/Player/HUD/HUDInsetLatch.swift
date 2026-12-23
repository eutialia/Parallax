#if !os(tvOS)
import SwiftUI

/// Latches the safe-area insets the HUD lays out by, so hiding the status bar with the chrome
/// can't reflow it mid-fade. The top inset pads the full-bleed top bars; the sides are dropped
/// live and re-added latched, so the full-bleed layers (scrim, centre transport) still span the
/// screen. Three rules:
/// 1. While the status bar is expected visible, adopt EVERY reported inset —
///    including a top of 0, which is legitimate in iPhone landscape (the old `inset > 0`
///    ratchet rejected it and left a stale ~59pt portrait inset pushing the bar
///    down until the next portrait rotation). Safe-area changes arrive as ONE
///    discrete old→new event per status-bar toggle, so this can reposition at
///    most once — never follow the bar's slide animation.
/// 2. While we hid the bar ourselves (chrome hidden / drag-scrub), keep the last
///    value: the transient collapse mid-fade is exactly what the latch exists to
///    ignore. There is deliberately NO re-read when visibility flips back on — at
///    that instant the insets still read the hidden state, and adopting them
///    dropped the top bar a status-bar height during every scrub release (the
///    post-review regression).
/// 3. A new canvas while the bar is hidden (a rotation, or the iPhone Duo folding onto the
///    other display) adopts what rule 2 would keep stale. The sides always adopt: the Dynamic
///    Island moves to a side in landscape, the Duo's displays reserve different columns, and
///    iPhone landscape shows no status bar whose return would correct them. The top adopts
///    only on rotation TO landscape on iPhone, whose landscape truth is always 0 (a hidden
///    rotation reports 0 → 0, which rule 1 can't see). iPad skips the top: its portrait and
///    landscape insets are equal, so the kept value is already right and adopting a
///    hidden-state 0 would only add a settle.
struct HUDInsetLatch: ViewModifier {
    let insets: EdgeInsets
    let statusBarVisible: Bool
    /// From the FULL-BLEED physical probe, not the safe-bounded reader — the
    /// safe-bounded size tracks the status bar, and its w>h flips spuriously
    /// in near-square Stage Manager windows.
    let canvas: CGSize
    /// iPhone only (`!isPad`): see rule 3.
    let adoptsLandscapeTop: Bool
    @Binding var latched: EdgeInsets

    func body(content: Content) -> some View {
        content
            .latchedSides(latched)
            .onChange(of: insets, initial: true) { _, value in
                if statusBarVisible, latched != value { latched = value }
            }
            .onChange(of: canvas) { old, new in
                let toLandscape = new.width > new.height && old.width <= old.height
                let next = EdgeInsets(
                    top: toLandscape && adoptsLandscapeTop ? insets.top : latched.top,
                    leading: insets.leading,
                    bottom: latched.bottom,
                    trailing: insets.trailing
                )
                if latched != next { latched = next }
            }
    }
}

private extension View {
    /// Drops the live side insets and re-adds the latched ones, so a layer that must line up
    /// with the HUD (the double-tap seek bar) lays out in the same rect while the bar is hidden.
    func latchedSides(_ insets: EdgeInsets) -> some View {
        safeAreaPadding(.leading, insets.leading)
            .safeAreaPadding(.trailing, insets.trailing)
            .ignoresSafeArea(.container, edges: .horizontal)
    }
}
#endif
