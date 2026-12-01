import CoreGraphics
import Foundation
import ParallaxSubtitles
import Testing

/// The subtitle style a user picks, laid over a converted SRT or WebVTT line: by the player
/// through its display, and by the Settings preview on a renderer of its own.
@Suite("Style override", .timeLimit(.minutes(1)))
struct StyleOverrideTests {
    private static let probeCanvas = CGSize(width: 640, height: 360)

    /// libass keeps the override style's `Name` pointer rather than a copy, so pushing one
    /// style after another onto the same renderer is the shape that exposes a lifetime mistake
    /// under the address sanitizer. A change of font builds a new renderer instead.
    @MainActor
    @Test("changing my subtitle style twelve times in a row, its font among them, keeps the line on screen")
    func repeatedStyleChanges() async throws {
        let srt = try fixture("sidecar.srt")
        let display = SubtitleDisplay { _ in .data(srt) }
        let events = DisplayEvents(of: display)
        display.show(SubtitleDocument(url: URL(string: "smb://share/film.srt")!, languageCode: nil))
        await events.reach(1)

        var family = SubtitleRenderer.standardFontFamily
        for step in 0..<12 {
            let next = (step / 3).isMultiple(of: 2) ? SubtitleFontBundle.sansFamily : SubtitleFontBundle.serifCueFamily
            let generation = display.rendererGeneration
            display.applyAppearance(converted: SubtitleStyleOverride(
                fontFamily: next,
                fontScale: 1 + Double(step) / 10,
                primaryColor: SubtitleColor(red: Double(step) / 12, green: 1, blue: 0)
            ))
            if next != family { await display.installed(after: generation) }
            family = next

            #expect(try await inkDrawn(by: try #require(display.renderer), at: 2).pixels.isEmpty == false, "step \(step)")
        }
    }

    @Test("the opaque box style paints a solid box behind the line")
    func opaqueBox() async throws {
        let renderer = try await loaded("sidecar.srt", canvas: Self.probeCanvas)
        let plain = try await renderer.drawing(at: 2)
        await renderer.setStyle(SubtitleStyleOverride(opaqueBox: true))
        let boxed = try await renderer.drawing(at: 2)

        let plainRect = plain.frame.imageRect
        let boxedRect = boxed.frame.imageRect
        #expect(boxedRect.minX < plainRect.minX && boxedRect.maxX > plainRect.maxX)
        #expect(boxedRect.minY < plainRect.minY && boxedRect.maxY > plainRect.maxY)

        let aboveTheGlyphs = (x: Int(plainRect.midX), y: Int(plainRect.minY) - 3)
        #expect(plain.pixel(x: aboveTheGlyphs.x, y: aboveTheGlyphs.y).alpha == 0)
        #expect(boxed.pixel(x: aboveTheGlyphs.x, y: aboveTheGlyphs.y).alpha > 250)

        #expect(try #require(boxed.opaqueFraction) > 0.55)
        #expect(try #require(plain.opaqueFraction) < 0.4)
    }

    /// The measured width carries a near-constant antialiasing fringe, a larger share of a
    /// smaller glyph, hence the tolerance.
    @Test("a size setting scales the text width in proportion, and a size of one draws the line as it comes")
    func sizeScalesWidth() async throws {
        let renderer = try await loaded("sidecar.srt", canvas: Self.probeCanvas)
        let asItComes = try await renderer.drawing(at: 2)
        let natural = try #require(asItComes.ink).width

        var widths: [Double] = []
        for scale in [0.6, 0.7, 0.8, 2] {
            await renderer.setStyle(SubtitleStyleOverride(fontScale: scale))
            let width = try #require(try await renderer.drawing(at: 2).ink).width
            #expect(abs(width / natural - scale) < 0.05, "scale \(scale) drew \(width / natural) of the width")
            widths.append(width)
        }
        #expect(widths == widths.sorted() && Set(widths).count == widths.count, "\(widths)")

        await renderer.setStyle(SubtitleStyleOverride(fontScale: 1))
        #expect(try await renderer.drawing(at: 2) == asItComes)
    }
}

extension Drawing {
    /// Share of the drawn rect that is near-fully opaque.
    var opaqueFraction: Double? {
        pixels.map { Double($0.opaque.count) / Double($0.width * $0.height) }
    }
}
