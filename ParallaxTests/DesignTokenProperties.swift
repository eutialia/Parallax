import SwiftUI
import Testing
import UIKit
@testable import Parallax

@Suite("Design tokens")
@MainActor
struct DesignTokenProperties {
    private struct RGBA: Equatable {
        var red, green, blue, alpha: CGFloat
    }

    private func resolve(_ color: Color, dark: Bool) -> RGBA {
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        var rgba = RGBA(red: 0, green: 0, blue: 0, alpha: 0)
        UIColor(color).resolvedColor(with: traits)
            .getRed(&rgba.red, green: &rgba.green, blue: &rgba.blue, alpha: &rgba.alpha)
        return rgba
    }

    private func expected(_ hex: UInt32, alpha: Double) -> RGBA {
        RGBA(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
             blue: CGFloat(hex & 0xFF) / 255, alpha: CGFloat(alpha))
    }

    private func isClose(_ a: RGBA, _ b: RGBA) -> Bool {
        [a.red - b.red, a.green - b.green, a.blue - b.blue, a.alpha - b.alpha].allSatisfy { abs($0) < 0.001 }
    }

    /// Every channel at its ends and either side of its middle, in every position of the hex, so
    /// a swapped or shifted channel shows. The dark face is the light one inverted, so a face
    /// resolved for the wrong appearance shows too.
    @Test("a two-faced colour resolves to its light hex and alpha in light mode and its dark ones in dark mode")
    func resolvesEachFace() {
        let levels: [UInt32] = [0x00, 0x01, 0x7F, 0x80, 0xFE, 0xFF]
        let alphas = [0, 0.004, 0.5, 0.996, 1]
        for red in levels {
            for green in levels {
                for blue in levels {
                    let light = red << 16 | green << 8 | blue
                    let dark = light ^ 0xFFFFFF
                    for (lightAlpha, darkAlpha) in zip(alphas, alphas.reversed()) {
                        let color = Color(light: light, lightAlpha: lightAlpha, dark: dark, darkAlpha: darkAlpha)
                        #expect(isClose(resolve(color, dark: false), expected(light, alpha: lightAlpha)),
                                "light \(String(light, radix: 16)) @ \(lightAlpha)")
                        #expect(isClose(resolve(color, dark: true), expected(dark, alpha: darkAlpha)),
                                "dark \(String(dark, radix: 16)) @ \(darkAlpha)")
                    }
                }
            }
        }
    }

    /// WCAG's contrast between a color and white, 1 to 21. It asks for 3 for large words and icons.
    private func contrastWithWhite(_ color: Color, dark: Bool) -> Double {
        let face = resolve(color, dark: dark)
        let linear = [face.red, face.green, face.blue].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 1.05 / (0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2] + 0.05)
    }

    /// The system fills the sidebar's selected row with the tint and always writes on it in white.
    @Test("the iPad sidebar's selected row shows its name, in light and in dark mode", arguments: [false, true])
    func sidebarTintCarriesWhiteWords(dark: Bool) {
        #expect(contrastWithWhite(.sidebarTint, dark: dark) >= 3)
    }

    /// A panel holds cards, a card holds tiles: a corner radius that isn't ordered by
    /// nesting depth reads as a mis-rounded child poking out of its parent. The numbers get
    /// retuned; the ordering does not.
    @Test("the radius and spacing scales stay strictly ordered")
    func metricScalesAreOrdered() {
        let radii = [Radius.flat, Radius.textLine, Radius.badge, Radius.chip, Radius.tile, Radius.card, Radius.panel]
        let spacing = [Space.s3, Space.s8, Space.s12, Space.s16, Space.s22, Space.s30, Space.s40]
        for scale in [radii, spacing] {
            #expect(zip(scale, scale.dropFirst()).allSatisfy { $0 < $1 }, "\(scale)")
        }
    }

    /// The scope chips signal selection with fill alone (`SearchScopeChips`), so the resting fill
    /// stays clearly quieter than the selected one on both faces, or four chips read as four
    /// selections. The alphas are tuned by eye; the ordering is not.
    @Test("a resting chip's fill stays clearly quieter than a selected chip's, in both appearances", arguments: [false, true])
    func restingChipIsQuieter(dark: Bool) {
        #expect(resolve(.chipRestFill, dark: dark).alpha < resolve(.chipSelectedFill, dark: dark).alpha - 0.2)
    }
}
