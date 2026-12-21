import Observation

/// The Home carousel's page state, hoisted OUT of the carousel view because the hero's two halves
/// no longer live together: on iPhone/iPad the artwork is a fixed `heroBackdrop` behind the scroll
/// view while the foreground rides the scroll content, so a `@State` inside either half would be
/// invisible to the other. `HomeView` owns one of these and feeds both.
///
/// `@Observable` also keeps the insulation the old `@State` had: the artwork slots (`evenPage`,
/// `oddPage`, `oddSlotOpacity`) are read only by the artwork, so a drag or settle re-renders the
/// picture without touching the foreground column, the page dots, or `HomeView`'s body.
///
/// Every mutation is plain; the carousel view wraps each one in its own animation curve.
@Observable
@MainActor
public final class HomeHeroCarouselState {
    /// Continuous artwork crossfade driver — integers are settled pages, fractions are mid-fade.
    /// Projected into the parity-pinned artwork slots (`evenPage`, `oddPage`, `oddSlotOpacity`).
    private var position: Double = 0
    /// Page index held in the even-parity artwork slot (`evenPage.isMultiple(of: 2)`).
    public private(set) var evenPage: Int = 0
    /// Page index held in the odd-parity artwork slot (`!oddPage.isMultiple(of: 2)`).
    public private(set) var oddPage: Int = 1
    /// Opacity of the odd-parity slot (`0` = showing `evenPage`, `1` = showing `oddPage`).
    /// Animated directly by CoreAnimation on settle so `CrossfadeArtwork` needs no `Animatable`
    /// conformance and never re-evaluates its `body` per frame.
    public private(set) var oddSlotOpacity: Double = 0
    /// The settled page the foreground + dots show. Deliberately separate from `position`: the
    /// artwork crossfades continuously while the text swaps only on settle.
    public private(set) var displayedPage = 0
    /// Drives the foreground's hide-while-dragging transition.
    public private(set) var isDragging = false
    private var gestureStart: Double?

    public init() {}

    /// A changed entry SET snaps back to the first page. Compared on ids by the caller, so a
    /// favorite toggle doesn't reset the carousel.
    public func reset() {
        position = 0
        evenPage = 0
        oddPage = 1
        oddSlotOpacity = 0
        displayedPage = 0
        gestureStart = nil
        isDragging = false
    }

    /// Hides the foreground the moment a drag begins — any travel, not distance-based. It stays
    /// hidden until `showPage(_:)` brings the settled page back.
    public func beginDragging() {
        isDragging = true
    }

    public func drag(translationX: Double, width: Double) {
        let start = gestureStart ?? position
        gestureStart = start
        position = clampedPage(start - translationX / width, around: start)
        syncParitySlots()
    }

    /// The page a released drag settles on. Projects with velocity so a flick commits
    /// (UIScrollView-style); one page per gesture.
    public func endDrag(translationX: Double, velocityX: Double, width: Double) -> Int {
        let start = gestureStart ?? position
        gestureStart = nil
        let projectedX = translationX + velocityX * 0.3
        return Int(clampedPage(start - projectedX / width, around: start).rounded())
    }

    /// Moves the artwork onto `target`.
    public func settleArtwork(on target: Int) {
        position = Double(target)
        syncParitySlots()
    }

    /// Keeps the two parity-pinned artwork slots (`evenPage` underneath, `oddPage` on top) in sync
    /// with `position`. At an integer page only the landed slot updates and `oddSlotOpacity` moves
    /// to `0` or `1`, leaving the departing slot untouched so its fade runs cleanly on the GPU
    /// without a settle-frame swap.
    private func syncParitySlots() {
        let lower = Int(position.rounded(.down))
        let frac = position - Double(lower)
        if frac == 0 {
            if lower.isMultiple(of: 2) {
                evenPage = lower
                oddSlotOpacity = 0
            } else {
                oddPage = lower
                oddSlotOpacity = 1
            }
        } else if lower.isMultiple(of: 2) {
            evenPage = lower
            oddPage = lower + 1
            oddSlotOpacity = frac
        } else {
            oddPage = lower
            evenPage = lower + 1
            oddSlotOpacity = 1 - frac
        }
    }

    /// Shows the foreground for `target` — re-inserting it after a drag, or swapping its page on
    /// auto-advance.
    public func showPage(_ target: Int) {
        isDragging = false
        displayedPage = target
    }

    /// One drag or flick moves at most one page: clamp the target to ±1 around where it began.
    /// The displayed page folded into `0..<count`: the carousel pages forward without end.
    public func page(of count: Int) -> Int {
        count > 0 ? ((displayedPage % count) + count) % count : 0
    }

    private func clampedPage(_ raw: Double, around start: Double) -> Double {
        min(start + 1, max(start - 1, raw))
    }
}
