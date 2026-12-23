import ParallaxFeatures
import ParallaxPlayback
import SwiftUI
import Testing
@testable import Parallax

@Suite("Subtitle settings preview")
@MainActor
struct SubtitleStageLightsProperties {
    /// An iPhone and an iPad, upright and on their side.
    private static let screens = [(390, 844), (844, 390), (834, 1210), (1210, 834)]
        .map { CGSize(width: $0.0, height: $0.1) }

    @Test("the sample stands in its light, in the middle, as far above the bottom of the screen as the player's subtitles do", arguments: screens, [(1, 0), (2, 0.18)])
    func sampleStandsWhereThePlayerDrawsIt(screen: CGSize, setting: (size: Double, liftRatio: Double)) async throws {
        let style = SubtitleStyle.standard.with {
            $0.foreground = .init(red: 1, green: 0, blue: 0)
            $0.fontScale = setting.size
            $0.verticalOffsetRatio = setting.liftRatio
        }
        let metrics = PlayerMetrics.forSurface(screen)
        let expected = metrics.subtitleBottom + setting.liftRatio * min(screen.width, screen.height)

        let stage = SubtitleStageLights(style: style).background(.black)
        let sample = try #require(await RenderedPixels.settled(stage, on: screen, read: sample))
        // The letters end within a line's height of the line's own bottom.
        let bottom = screen.height - sample.letters.maxY
        #expect(abs(bottom - expected) < metrics.subtitleFontSize, "\(bottom) for \(expected)")
        #expect(abs(sample.letters.midX - screen.width / 2) < metrics.subtitleFontSize)
        // The pool of light lies under the letters, lower the taller they are.
        #expect(abs(sample.brightestRow - sample.letters.midY) < sample.letters.height + metrics.subtitleFontSize, "\(sample)")
    }

    private struct Sample {
        /// Around everything red.
        var letters: CGRect
        /// Where the white light is strongest. Red letters and their black outline add none.
        var brightestRow: CGFloat
    }

    private func sample(in pixels: RenderedPixels) -> Sample? {
        var letters = CGRect.null
        var brightest = (row: 0, light: 0)
        for y in 0..<pixels.height {
            var light = 0
            for x in 0..<pixels.width {
                let color = pixels.color(x: x, y: y)
                light += color.blue
                if color.red > 150 && color.green < 90 && color.blue < 90 {
                    letters = letters.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            if light > brightest.light { brightest = (y, light) }
        }
        return letters.isNull ? nil : Sample(letters: letters, brightestRow: CGFloat(brightest.row))
    }
}
