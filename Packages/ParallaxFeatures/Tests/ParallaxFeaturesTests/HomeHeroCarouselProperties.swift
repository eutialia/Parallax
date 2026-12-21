import ParallaxCoreTestSupport
import ParallaxFeatures
import Testing

@MainActor
@Suite("The Home hero's swipe")
struct HomeHeroCarouselProperties {
    private static let cases = 2_000

    @Test("a swipe follows the finger at most one page from where it began, settles on the nearest page or one a flick reaches, and hides the text from the first touch until a page is shown")
    func swipe() {
        var random = SeededGenerator(seed: 0x73_7769_7065)
        let carousel = HomeHeroCarouselState()
        for _ in 0..<Self.cases {
            let width = Double.random(in: 200...1_400, using: &random)
            let start = effectivePosition(carousel)
            let shown = carousel.displayedPage
            #expect(start == start.rounded())

            carousel.beginDragging()
            #expect(carousel.isDragging)
            #expect(effectivePosition(carousel) == start && carousel.displayedPage == shown)

            var translation = 0.0
            var expectedPosition = start
            for _ in 0..<Int.random(in: 0...4, using: &random) {
                translation = Double.random(in: -2.5...2.5, using: &random) * width
                carousel.drag(translationX: translation, width: width)
                let followed = start - translation / width
                expectedPosition = min(start + 1, max(start - 1, followed))
                #expect(carousel.isDragging && carousel.displayedPage == shown)
                assertParitySlots(carousel, expectedPosition: expectedPosition)
            }

            if Int.random(in: 0..<10, using: &random) == 0 {
                carousel.reset()
                assertParitySlots(carousel, expectedPosition: 0)
                #expect(carousel.displayedPage == 0 && !carousel.isDragging)
                let after = Double.random(in: -0.9...0.9, using: &random) * width
                carousel.drag(translationX: after, width: width)
                assertParitySlots(carousel, expectedPosition: -after / width)
                carousel.reset()
                continue
            }

            let flick = Bool.random(using: &random)
            let velocity = flick ? Double.random(in: 5...12, using: &random) * width * (Bool.random(using: &random) ? 1 : -1) : 0
            if flick { translation = Double.random(in: -0.1...0.1, using: &random) * width }
            let dragged = effectivePosition(carousel)
            let target = carousel.endDrag(translationX: translation, velocityX: velocity, width: width)

            #expect(abs(effectivePosition(carousel) - dragged) < 1e-9 && carousel.isDragging && carousel.displayedPage == shown)
            #expect(abs(Double(target) - start) <= 1)
            if flick {
                #expect(Double(target) == start + (velocity < 0 ? 1 : -1))
            } else {
                let nearest = min(start + 1, max(start - 1, start - translation / width)).rounded()
                if abs(abs(translation / width).truncatingRemainder(dividingBy: 1) - 0.5) > 1e-6 {
                    #expect(Double(target) == nearest)
                }
            }

            carousel.settleArtwork(on: target)
            #expect(carousel.isDragging && carousel.displayedPage == shown)
            assertParitySlots(carousel, expectedPosition: Double(target))
            // Settling onto the opposite parity keeps the outgoing page in its slot so CoreAnimation
            // fades the top slot cleanly without a settle-frame slot swap.
            if target != Int(start) {
                if Int(start).isMultiple(of: 2) {
                    #expect(carousel.evenPage == Int(start) && carousel.oddPage == target && carousel.oddSlotOpacity == 1)
                } else {
                    #expect(carousel.oddPage == Int(start) && carousel.evenPage == target && carousel.oddSlotOpacity == 0)
                }
            }
            carousel.showPage(target)
            #expect(!carousel.isDragging && carousel.displayedPage == target)
            let count = Int.random(in: 1...12, using: &random)
            let page = carousel.page(of: count)
            #expect((0..<count).contains(page) && (page - target).isMultiple(of: count))
        }
    }

    @Test("even and odd artwork slots track continuous drag (including mid-drag reversal) and auto-advance without swapping the settled slot")
    func paritySlotsFollowDragAndAdvance() {
        let carousel = HomeHeroCarouselState()
        assertParitySlots(carousel, expectedPosition: 0)
        #expect(carousel.evenPage == 0 && carousel.oddPage == 1 && carousel.oddSlotOpacity == 0)

        // Auto-advance 0 → 1 → 2 → 3: the departing slot stays intact while the opposing slot takes over.
        carousel.settleArtwork(on: 1)
        #expect(carousel.evenPage == 0 && carousel.oddPage == 1 && carousel.oddSlotOpacity == 1)
        carousel.settleArtwork(on: 2)
        #expect(carousel.evenPage == 2 && carousel.oddPage == 1 && carousel.oddSlotOpacity == 0)
        carousel.settleArtwork(on: 3)
        #expect(carousel.evenPage == 2 && carousel.oddPage == 3 && carousel.oddSlotOpacity == 1)

        // Mid-drag reversal from odd page 3: dragging right previews 2, crossing 0 previews 4,
        // without disturbing the resting odd slot (3).
        carousel.beginDragging()
        carousel.drag(translationX: 100, width: 400) // position = 2.75
        #expect(carousel.oddPage == 3 && carousel.evenPage == 2 && abs(carousel.oddSlotOpacity - 0.75) < 1e-9)
        carousel.drag(translationX: -100, width: 400) // position = 3.25
        #expect(carousel.oddPage == 3 && carousel.evenPage == 4 && abs(carousel.oddSlotOpacity - 0.75) < 1e-9)
        carousel.reset()
        #expect(carousel.evenPage == 0 && carousel.oddPage == 1 && carousel.oddSlotOpacity == 0)
    }

    private func effectivePosition(_ carousel: HomeHeroCarouselState) -> Double {
        Double(carousel.evenPage) * (1 - carousel.oddSlotOpacity)
            + Double(carousel.oddPage) * carousel.oddSlotOpacity
    }

    private func assertParitySlots(_ carousel: HomeHeroCarouselState, expectedPosition: Double) {
        #expect(carousel.evenPage.isMultiple(of: 2))
        #expect(!carousel.oddPage.isMultiple(of: 2))
        #expect((0.0...1.0).contains(carousel.oddSlotOpacity))
        let lower = Int(expectedPosition.rounded(.down))
        let frac = expectedPosition - Double(lower)
        if frac == 0 {
            if lower.isMultiple(of: 2) {
                #expect(carousel.evenPage == lower && carousel.oddSlotOpacity == 0)
            } else {
                #expect(carousel.oddPage == lower && carousel.oddSlotOpacity == 1)
            }
        } else if lower.isMultiple(of: 2) {
            #expect(carousel.evenPage == lower && carousel.oddPage == lower + 1)
            #expect(abs(carousel.oddSlotOpacity - frac) < 1e-9)
        } else {
            #expect(carousel.oddPage == lower && carousel.evenPage == lower + 1)
            #expect(abs(carousel.oddSlotOpacity - (1 - frac)) < 1e-9)
        }
    }
}
