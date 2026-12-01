import CoreGraphics
import ParallaxCoreTestSupport
import ParallaxFeatures
import Testing

@Suite("Fold clearance")
struct FoldClearanceProperties {
    private static let cases = 2000

    private static func rect(_ random: inout SeededGenerator, in bounds: CGSize) -> CGRect {
        let width = CGFloat(Int.random(in: 1...Int(bounds.width), using: &random))
        let height = CGFloat(Int.random(in: 1...Int(bounds.height), using: &random))
        return CGRect(x: CGFloat(Int.random(in: 0...Int(bounds.width - width), using: &random)),
                      y: CGFloat(Int.random(in: 0...Int(bounds.height - height), using: &random)),
                      width: width, height: height)
    }

    /// A band the full width or height of the screen, as a hinge divides it.
    private static func fold(_ random: inout SeededGenerator, in screen: CGSize) -> CGRect {
        let thickness = CGFloat(Int.random(in: 1...60, using: &random))
        return Bool.random(using: &random)
            ? CGRect(x: 0, y: CGFloat(Int.random(in: 0...Int(screen.height - thickness), using: &random)),
                     width: screen.width, height: thickness)
            : CGRect(x: CGFloat(Int.random(in: 0...Int(screen.width - thickness), using: &random)), y: 0,
                     width: thickness, height: screen.height)
    }

    @Test("a control the fold would split moves just past it, below a fold across the screen and right of one down it, and a control clear of it stays put")
    func movesJustPastTheFoldItWouldSplit() {
        var random = SeededGenerator(seed: 0x666F_6C64)
        for _ in 0..<Self.cases {
            let screen = CGSize(width: CGFloat(Int.random(in: 320...1400, using: &random)),
                                height: CGFloat(Int.random(in: 320...1400, using: &random)))
            let fold = Self.fold(&random, in: screen)
            let control = Self.rect(&random, in: screen)

            let offset = FoldClearance.offset(for: control, avoiding: [fold])
            let placed = control.offsetBy(dx: offset.width, dy: offset.height)

            if !control.intersects(fold) {
                #expect(offset == .zero, "\(control) clear of \(fold)")
            } else if fold.width >= fold.height {
                #expect(offset.width == 0 && placed.minY == fold.maxY, "\(control) across \(fold) → \(offset)")
            } else {
                #expect(offset.height == 0 && placed.minX == fold.maxX, "\(control) down \(fold) → \(offset)")
            }
        }
    }

    @Test("a screen with no fold moves nothing")
    func noFoldMovesNothing() {
        var random = SeededGenerator(seed: 0x6E6F)
        for _ in 0..<200 {
            #expect(FoldClearance.offset(for: Self.rect(&random, in: CGSize(width: 900, height: 900)), avoiding: []) == .zero)
        }
    }
}
