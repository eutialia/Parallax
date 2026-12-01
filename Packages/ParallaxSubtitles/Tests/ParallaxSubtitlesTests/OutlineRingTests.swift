import CoreGraphics
import Foundation
import ParallaxSubtitles
import Testing

/// The ring around a converted line, read off the pixels: one opaque black band of the same
/// width on every side, ending abruptly, around a crisp fill. This is what catches the ring
/// turning back into a shadow or a blur.
@Suite("Outline ring", .timeLimit(.minutes(1)))
struct OutlineRingTests {

    /// One tall stem, at four times the size unless asked otherwise, so the bands are wide
    /// enough in whole pixels to measure.
    private func stem(canvas: CGSize = hdCanvas, scale: Double = 4) async throws -> RenderedPixels {
        let style = SubtitleStyleOverride(
            fontScale: scale, primaryColor: SubtitleColor(red: 0.92, green: 0.92, blue: 0.92), opaqueBox: false
        )
        return try #require(try await drawing(of: "stem.srt", at: 2, style: style, canvas: canvas).pixels)
    }

    private func bands(_ pixels: RenderedPixels) throws -> [(String, [UInt8])] {
        let stem = try #require(pixels.stem)
        return [
            ("left", pixels.outlineBand(from: stem.left, dx: -1, dy: 0)),
            ("right", pixels.outlineBand(from: stem.right, dx: 1, dy: 0)),
            ("above", pixels.outlineBand(from: stem.top, dx: 0, dy: -1)),
            ("below", pixels.outlineBand(from: stem.bottom, dx: 0, dy: 1)),
        ]
    }

    /// Above and below are compared exactly: a drop shadow is displaced, a ring never is.
    @Test("the ring is the same width on all four sides")
    func ringIsUniform() async throws {
        let measured = try bands(try await stem()).map { ($0.0, $0.1.count) }
        let widths = measured.map(\.1)

        #expect(widths.min() ?? 0 >= 4, "the ring is too thin to measure: \(measured)")
        #expect((widths.max() ?? 0) - (widths.min() ?? 0) <= 1, "the ring is not uniform: \(measured)")
        let width = Dictionary(uniqueKeysWithValues: measured)
        #expect(width["above"] == width["below"], "the ring is offset: \(width)")
    }

    @Test("the ring's outer edge is hard, not a falloff")
    func ringEdgeIsHard() async throws {
        for (name, band) in try bands(try await stem()) {
            let solidEnd = try #require(band.lastIndex { $0 >= 230 }, "\(name): \(band)")
            let fadeStart = band[solidEnd...].firstIndex { $0 < 26 } ?? band.count
            #expect(fadeStart - solidEnd - 1 <= 2, "\(name) takes \(fadeStart - solidEnd - 1)px to fade out: \(band)")
        }
    }

    @Test("the ring is opaque black right against the fill")
    func ringIsOpaque() async throws {
        for (name, band) in try bands(try await stem()) {
            #expect(band.first ?? 0 >= 242, "\(name) starts at \(band.first ?? 0)/255")
        }
    }

    /// Antialiasing is one pixel of partial coverage; a blurred fill takes the whole blur
    /// radius to get from the ring to the glyph.
    @Test("the fill keeps a crisp edge on every side")
    func fillEdgeStaysCrisp() async throws {
        let pixels = try await stem()
        let stem = try #require(pixels.stem)

        #expect(pixels.partialFillPixels(from: stem.left, dx: -1, dy: 0) <= 2)
        #expect(pixels.partialFillPixels(from: stem.right, dx: 1, dy: 0) <= 2)
        #expect(pixels.partialFillPixels(from: stem.top, dx: 0, dy: -1) <= 2)
        #expect(pixels.partialFillPixels(from: stem.bottom, dx: 0, dy: 1) <= 2)
    }

    /// The ring is 4% of the em (DESIGN.md); its width on screen is that fraction of the text's
    /// size there, on a phone's canvas as on a television's, and at every size setting: libass
    /// scales the ring by the factor it scales the glyphs by.
    @Test("the ring is 4% of the text size, on every screen size and at every size setting", arguments: [
        (1080.0, 4.0), (1440.0, 4.0), (1080.0, 6.0),
    ])
    func ringIsFourPercentOfTheText(canvasHeight: Double, scale: Double) async throws {
        let canvas = CGSize(width: canvasHeight * 16 / 9, height: canvasHeight)
        let textSize = canvasHeight * SubtitleRenderer.convertedScriptFontFraction * scale

        let widths = try bands(try await stem(canvas: canvas, scale: scale)).map(\.1.count)

        let expected = 0.04 * textSize
        #expect(widths.allSatisfy { abs(Double($0) - expected) <= 1.5 }, "expected \(expected) px, drew \(widths)")
    }
}

// MARK: - Measurement

private extension RenderedPixels {

    func isFill(_ x: Int, _ y: Int) -> Bool {
        guard x >= 0, x < width, y >= 0, y < height else { return false }
        return Self.isFill(self[x, y])
    }

    func isPartialFill(_ x: Int, _ y: Int) -> Bool {
        guard x >= 0, x < width, y >= 0, y < height else { return false }
        return (40...200).contains(Int(self[x, y].red))
    }

    /// The four edge midpoints of the fill in the frame: top and bottom from its
    /// bounding box, left and right from the row halfway down — the stem of an
    /// "I", clear of its serifs.
    var stem: (left: (x: Int, y: Int), right: (x: Int, y: Int),
               top: (x: Int, y: Int), bottom: (x: Int, y: Int))? {
        guard let fill = bounds(where: isFill) else { return nil }
        let midY = (fill.minY + fill.maxY) / 2
        let row = (0..<width).filter { isFill($0, midY) }
        guard let left = row.first, let right = row.last else { return nil }
        let midX = (left + right) / 2
        return (
            left: (left, midY), right: (right, midY),
            top: (midX, fill.minY), bottom: (midX, fill.maxY)
        )
    }

    /// Ring alpha stepping away from a fill edge, past the glyph's own
    /// antialiasing and stopping where the ring does. Black-only: a pixel the
    /// glyph still tints is not part of the band.
    func outlineBand(from edge: (x: Int, y: Int), dx: Int, dy: Int) -> [UInt8] {
        var band: [UInt8] = []
        var x = edge.x + dx, y = edge.y + dy
        while x >= 0, x < width, y >= 0, y < height {
            let pixel = self[x, y]
            if pixel.red >= 40 {
                guard band.isEmpty else { break }   // still inside the fill's fringe
            } else {
                if pixel.alpha < 3 { break }
                band.append(pixel.alpha)
            }
            x += dx
            y += dy
        }
        return band
    }

    /// How many pixels the fill takes to go from absent to solid — one, plus the
    /// antialiasing, unless a blur landed on the glyph.
    func partialFillPixels(from edge: (x: Int, y: Int), dx: Int, dy: Int) -> Int {
        var count = 0
        var x = edge.x + dx, y = edge.y + dy
        while x >= 0, x < width, y >= 0, y < height, isPartialFill(x, y) {
            count += 1
            x += dx
            y += dy
        }
        return count
    }
}
