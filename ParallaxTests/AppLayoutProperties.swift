import CoreGraphics
import Testing
@testable import Parallax

@Suite("Layout metrics")
@MainActor
struct AppLayoutProperties {
    private nonisolated static let idioms: [AppIdiom] = [.compact, .regular, .tv]

    /// Scroll adjustments either side of zero, with the near misses, a rubber-band's worth of
    /// pull-down and a long feed's worth of scroll.
    private static let adjustments: [CGFloat] =
        [-10_000, -1, -.ulpOfOne, 0, .ulpOfOne, 1, 10_000]
        + stride(from: -900, through: 900, by: 12.5).map { $0 }

    private static let bandHeights: [CGFloat] = [-1, 0, 0.5, 1, 220, 480, 1080]

    /// A 16:9 tile is far wider than a 2:3 poster at the same column width, so a landscape grid
    /// that matched the poster count would draw short, cramped tiles.
    @Test("a landscape grid runs fewer columns than a poster grid", arguments: idioms)
    func landscapeGridsAreThinner(idiom: AppIdiom) {
        #expect(AppLayout.landscapeGridColumns(idiom: idiom) < AppLayout.posterGridColumns(idiom: idiom))
    }

    @Test("scrolling into the feed moves the hero art at half the content's speed, and a pull-down never shifts it")
    func parallaxLagsAtHalfSpeed() {
        for adjustment in Self.adjustments {
            let shift = HeroMetrics.parallaxShift(forScrollAdjustment: adjustment)
            #expect(shift >= 0, "\(adjustment)")
            if adjustment >= 0 {
                #expect(shift == 0, "\(adjustment)")
            } else {
                let further = HeroMetrics.parallaxShift(forScrollAdjustment: adjustment - 10)
                #expect(abs(further - shift - 5) < 1e-9, "\(adjustment)")
            }
        }
    }

    @Test("the hero art follows the page until its band has scrolled off, then stays off")
    func heroLeavesWithItsBand() {
        for width: CGFloat in [320, 393, 600, 1024, 1920] {
            for regularWidth in [false, true] {
                let height = HeroMetrics.bandHeight(forWidth: width, regularWidth: regularWidth)
                for offset in Self.adjustments {
                    let bottom = height + HeroMetrics.scrollAdjustment(contentOffset: offset, bandHeight: height)
                    #expect(bottom == max(0, height - offset), "\(offset) at \(width)")
                }
            }
        }
    }

    @Test("a pull-down grows the hero art to fill the gap it opens; anything else, or a band with no height, leaves it at 1×")
    func stretchFillsThePullDown() {
        for height in Self.bandHeights {
            var previous: CGFloat = 1
            for adjustment in Self.adjustments.sorted() {
                let scale = HeroMetrics.stretchScale(forScrollAdjustment: adjustment, bandHeight: height)
                #expect(scale.isFinite && scale >= previous, "\(adjustment) over \(height)")
                previous = scale
                if adjustment <= 0 || height <= 0 {
                    #expect(scale == 1, "\(adjustment) over \(height)")
                } else {
                    #expect(abs(scale * height - (height + adjustment)) <= 1e-9 * (height + adjustment),
                            "\(adjustment) over \(height)")
                }
            }
        }
    }
}
