import SwiftUI
import ParallaxFeatures

/// Positions the floating bubble on the playhead, clamped so it never leaves the bar's
/// span: near either end the bubble parks at the edge while the handle keeps travelling
/// (the system players' behavior). Unclamped, the playhead-centred bubble ran past the
/// screen on portrait iPhone — the 26pt `phonePadX` inset can't absorb half a time
/// label. A bubble wider than the bar itself (degenerate multitask window) centres.
/// Measures the bubble's full `CGSize` so the vertical gap holds whether the bubble carries
/// text alone, a chapter caption, or a preview card above it.
/// Owns the measured size so `PlayerProgressBar` keeps its value-only memberwise init
/// (a private `@State` on the struct would make that init private to its file).
struct ClampedBubblePosition: ViewModifier {
    let barWidth: CGFloat
    let playheadX: CGFloat
    let estimatedWidth: CGFloat
    let estimatedHeight: CGFloat
    let clearance: CGFloat
    @State private var size: CGSize = .zero

    func body(content: Content) -> some View {
        let width = size.width > 0 ? size.width : estimatedWidth
        let height = size.height > 0 ? size.height : estimatedHeight
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .position(x: barWidth > width
                          ? min(max(playheadX, width / 2), barWidth - width / 2)
                          : barWidth / 2,
                      y: -(height / 2 + clearance))
    }
}

/// The scrub bar's hit region: the row's rect grown DOWNWARD only, over the times. Out-of-bounds
/// hits are delivered because no ancestor in the bar's chain clips — adding a
/// `.clipped()`/`.clipShape` anywhere above the scrubber would silently kill
/// the extra grab zone.
struct BottomExtendedRectangle: Shape {
    var bottomExtension: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY,
                    width: rect.width, height: rect.height + bottomExtension))
    }
}

/// Attaches the iOS drag-to-seek gesture ONLY when a handler is present, so the tvOS
/// path (handlers nil, bar driven by the remote inside a focusable Button) gets no
/// gesture that could fight the focus engine. `DragGesture` is unavailable on tvOS, so
/// the whole gesture path is compiled out there — the remote drives the bar instead.
///
/// The drag is RELATIVE: the displayed fraction is captured at drag start and the
/// finger's translation moves the playhead from there — grabbing any part of the bar
/// is grabbing the handle. (The old absolute `location.x / width` mapping made a bare
/// touch JUMP the playhead to the tap point.) `minimumDistance` keeps plain taps from
/// engaging at all: no jump, no pause, no seek.
struct ScrubGesture: ViewModifier {
    let width: CGFloat
    /// The bar's currently displayed fraction — the relative drag's anchor.
    let played: Double
    let onChanged: ((Double) -> Void)?
    let onEnded: ((Double) -> Void)?
    @State private var startFraction: Double? = nil
    #if !os(tvOS)
    /// Gesture liveness. `onEnded` only fires when a drag SUCCEEDS — a system steal
    /// (home-indicator swipe under the bar, notification pull) cancels the gesture
    /// with no callback at all, which would strand `startFraction` AND the parent's
    /// whole scrub state (engine paused, chrome collapsed, next grab anchored at the
    /// old drag's start). `@GestureState` is the one thing the system resets even on
    /// cancellation, so its false-flip is the cancel signal.
    @GestureState private var dragActive = false
    /// The last fraction reported to `onChanged` — what a detected cancel commits.
    @State private var lastReported: Double? = nil
    #endif

    func body(content: Content) -> some View {
        #if os(tvOS)
        content
        #else
        if onChanged == nil && onEnded == nil {
            content
        } else {
            content.gesture(
                DragGesture(minimumDistance: PlayerDrag.scrubSlop, coordinateSpace: .local)
                    .updating($dragActive) { _, active, _ in active = true }
                    .onChanged { v in
                        guard width > 0 else { return }
                        let base = startFraction ?? played
                        if startFraction == nil { startFraction = base }
                        let fraction = (base + v.translation.width / width).unitClamped
                        lastReported = fraction
                        onChanged?(fraction)
                    }
                    .onEnded { v in
                        guard width > 0 else { return }
                        let base = startFraction ?? played
                        startFraction = nil
                        lastReported = nil
                        onEnded?((base + v.translation.width / width).unitClamped)
                    }
            )
            // Cancellation path: `dragActive` resets to false with `lastReported`
            // still set only when the system killed the drag without `onEnded`.
            // Route it through the normal end at the last reported fraction so the
            // parent commits/resumes instead of stranding paused. (A normal end
            // clears `lastReported` first, so this never double-fires.)
            .onChange(of: dragActive) { _, active in
                guard !active, let fraction = lastReported else { return }
                startFraction = nil
                lastReported = nil
                onEnded?(fraction)
            }
        }
        #endif
    }
}

/// Applies a content-transition animation ONLY when one is supplied. A nil leaves the
/// ambient behavior untouched (other callers' digit roll), whereas `.animation(nil, value:)`
/// would actively DISABLE it — stopping the bubble's roll on the iOS/full-HUD paths.
struct OptionalDigitRoll: ViewModifier {
    let animation: Animation?
    let value: Double
    func body(content: Content) -> some View {
        if let animation { content.animation(animation, value: value) }
        else { content }
    }
}

/// The ghost handle's soft outward light, and a genuine no-op at radius 0.
///
/// Structural rather than a `.shadow(color: .clear)`: the glow needs a `compositingGroup` so the
/// fill and its outline cast ONE light instead of two, and that group is an offscreen pass. The
/// concrete handle is on screen for the whole film and never glows — it must not pay for a pass
/// it doesn't use, sixty times a second, on a drag.
struct ScrubGhostGlow: ViewModifier {
    let color: Color
    let radius: CGFloat

    func body(content: Content) -> some View {
        if radius > 0 {
            content.compositingGroup().dropShadow(.playerGlow(color, radius: radius))
        } else {
            content
        }
    }
}
