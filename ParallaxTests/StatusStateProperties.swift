import SwiftUI
import Testing
import UIKit
@testable import Parallax

#if !os(tvOS)
/// Not on Apple TV: the app sets no tint there, and the button colors its own label.
@Suite("Status screens")
@MainActor
struct StatusStateProperties {
    /// The system writes white on a prominent button, and the app's tint is white in dark mode.
    @Test("a status screen's button shows its words, in light and in dark mode", arguments: [UIUserInterfaceStyle.light, .dark])
    func buttonShowsItsWords(style: UIUserInterfaceStyle) async throws {
        let screen = StatusStateView(
            title: "Sign-In Refused", systemImage: "key.slash", message: nil, action: .button("Enter Password…") {}
        )
        .tint(Color.label)
        .background(style == .dark ? .black : .white)

        let wordPixels = try #require(
            await RenderedPixels.settled(screen, on: CGSize(width: 390, height: 844), in: style) { wordPixels(in: $0, style) },
            "the button was not drawn"
        )
        #expect(wordPixels > 100)
    }

    /// How many pixels stand out from the button they are on. The button is the one thing here with a
    /// long unbroken line of the tint: white in dark mode, near black in light.
    private func wordPixels(in pixels: RenderedPixels, _ style: UIUserInterfaceStyle) -> Int? {
        func brightness(_ x: Int, _ y: Int) -> Int {
            let color = pixels.color(x: x, y: y)
            return (color.red + color.green + color.blue) / 3
        }
        func isTint(_ x: Int, _ y: Int) -> Bool { style == .dark ? brightness(x, y) > 200 : brightness(x, y) < 60 }

        let middle = pixels.width / 2
        let across = (middle - 50)..<(middle + 50)
        let solid = (0..<pixels.height).filter { y in across.allSatisfy { isTint($0, y) } }
        guard let top = solid.first, let bottom = solid.last else { return nil }
        return (top...bottom).reduce(0) { sum, y in
            sum + across.count { style == .dark ? brightness($0, y) < 100 : brightness($0, y) > 160 }
        }
    }
}
#endif
