import Testing
import ParallaxCoreTestSupport
@testable import ParallaxPlayback

@Suite("MediaThumbnailer — properties")
struct MediaThumbnailerProperties {
    @Test("a thumbnail is as tall as its source is shown, up to 320, and keeps the shape it is shown at, upright")
    func thumbnailSizeKeepsTheShownShape() {
        var random = SeededGenerator(seed: 0x7468_756D_6273)
        for _ in 0..<2_000 {
            let width = Int.random(in: 2...8_192, using: &random)
            let height = Int.random(in: 2...4_320, using: &random)
            let pixelAspect = [1, 4.0 / 3, 3.0 / 4, 64.0 / 45, 32.0 / 27, 8.0 / 9].randomElement(using: &random)!
            let turned = Bool.random(using: &random)
            let size = ThumbnailSize(width: width, height: height, pixelAspect: pixelAspect, turnedAQuarter: turned)
            let shownWidth = Double(width) * pixelAspect
            let (uprightWidth, uprightHeight) = turned ? (Double(height), shownWidth) : (shownWidth, Double(height))
            let input = "\(width)×\(height) at \(pixelAspect), turned \(turned)"
            #expect(size.shown.height == min(Int(uprightHeight.rounded()), 320), "\(input) gave \(size.shown)")
            let widthForShape = uprightWidth / uprightHeight * Double(size.shown.height)
            // A picture too narrow for one pixel at that height is kept one pixel wide.
            #expect(abs(Double(size.shown.width) - max(widthForShape, 1)) <= 1, "\(input) gave \(size.shown)")
            #expect(turned ? size.scaled == (size.shown.height, size.shown.width) : size.scaled == size.shown)
        }
    }

    @Test("a thumbnail is taken at or after the file's start and before its end")
    func thumbnailTimeIsInsideTheFile() {
        var random = SeededGenerator(seed: 0x706F_7369_7469)
        for _ in 0..<2_000 {
            let start = Int64.random(in: -10_000_000_000...100_000_000_000_000, using: &random)
            let duration = Int64.random(in: 1...1_000_000_000_000_000, using: &random)
            let time = ThumbnailPosition.time(start: start, duration: duration)
            #expect(time >= start && time < start + duration, "\(start) + \(duration) gave \(time)")
        }
    }
}
