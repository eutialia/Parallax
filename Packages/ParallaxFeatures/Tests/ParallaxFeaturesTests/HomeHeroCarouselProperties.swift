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
            let start = carousel.position
            let shown = carousel.displayedPage
            #expect(start == start.rounded())

            carousel.beginDragging()
            #expect(carousel.isDragging)
            #expect(carousel.position == start && carousel.displayedPage == shown)

            var translation = 0.0
            for _ in 0..<Int.random(in: 0...4, using: &random) {
                translation = Double.random(in: -2.5...2.5, using: &random) * width
                carousel.drag(translationX: translation, width: width)
                let followed = start - translation / width
                #expect(abs(carousel.position - min(start + 1, max(start - 1, followed))) < 1e-9)
                #expect(carousel.isDragging && carousel.displayedPage == shown)
            }

            if Int.random(in: 0..<10, using: &random) == 0 {
                carousel.reset()
                #expect(carousel.position == 0 && carousel.displayedPage == 0 && !carousel.isDragging)
                let after = Double.random(in: -0.9...0.9, using: &random) * width
                carousel.drag(translationX: after, width: width)
                #expect(abs(carousel.position + after / width) < 1e-9)
                carousel.reset()
                continue
            }

            let flick = Bool.random(using: &random)
            let velocity = flick ? Double.random(in: 5...12, using: &random) * width * (Bool.random(using: &random) ? 1 : -1) : 0
            if flick { translation = Double.random(in: -0.1...0.1, using: &random) * width }
            let dragged = carousel.position
            let target = carousel.endDrag(translationX: translation, velocityX: velocity, width: width)

            #expect(carousel.position == dragged && carousel.isDragging && carousel.displayedPage == shown)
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
            #expect(carousel.position == Double(target) && carousel.isDragging && carousel.displayedPage == shown)
            carousel.showPage(target)
            #expect(!carousel.isDragging && carousel.displayedPage == target)
            let count = Int.random(in: 1...12, using: &random)
            let page = carousel.page(of: count)
            #expect((0..<count).contains(page) && (page - target).isMultiple(of: count))
        }
    }
}
