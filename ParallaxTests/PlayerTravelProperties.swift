#if !os(tvOS)
import SwiftUI
import Testing
@testable import Parallax

/// The player slides in, follows the finger and slides out as one card. Two shipped versions let
/// layout see that travel: the black floor, then the picture and the centre buttons, sat low
/// through the slide-in and jumped up under the status bar as it landed.
@Suite("The player's travel")
@MainActor
struct PlayerTravelProperties {
    /// A pull just begun, the last points of the slide-in, either side of a status bar's height,
    /// a card dragged up or sideways, and one most of the way off the screen.
    private nonisolated static let travels = [
        CGSize(width: 0, height: 3), CGSize(width: 0, height: 14), CGSize(width: 0, height: 61),
        CGSize(width: 0, height: 63), CGSize(width: 40, height: 200), CGSize(width: -40, height: 90),
        CGSize(width: 0, height: 380),
    ]

    /// Where each kind of view the player is made of starts, from the top of the screen.
    private struct Tops {
        /// The picture and the black floor: they fill the screen.
        var fullBleed: Int
        /// The top bar: it stays clear of the status bar.
        var bar: Int
        /// The play button and the loading ring: centered on the screen.
        var center: Int
    }

    @Test("the picture, the centre buttons and the bars all move by exactly the travel", arguments: travels)
    func everyViewMovesTogether(travel: CGSize) async throws {
        let rest = try #require(await tops(at: .zero))
        let moved = try #require(await tops(at: travel))
        let distance = Int(travel.height)

        #expect(rest.fullBleed == 0)
        #expect(rest.bar > 0, "needs a screen with a status bar")
        // An edge that lands between two pixels is drawn in either.
        #expect(abs(moved.fullBleed - rest.fullBleed - distance) <= 1)
        #expect(abs(moved.bar - rest.bar - distance) <= 1)
        #expect(abs(moved.center - rest.center - distance) <= 1)
    }

    private func tops(at travel: CGSize) async throws -> Tops? {
        let screen = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene).screen.bounds.size
        let mark = CGSize(width: 40, height: 40)
        let player = ZStack {
            Color(red: 1, green: 0, blue: 0).ignoresSafeArea()
            FoldClearingCenter(footprint: mark) {
                Color(red: 0, green: 0, blue: 1).frame(width: mark.width, height: mark.height)
            }
            Color(red: 0, green: 1, blue: 0).frame(width: mark.width, height: mark.height)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .playerTravel(travel)

        let center = Int(screen.width / 2 + travel.width), side = center - Int(mark.width)
        return try await RenderedPixels.settled(player, on: screen) { pixels in
            func top(x: Int, where matches: ((red: Int, green: Int, blue: Int)) -> Bool) -> Int? {
                (0..<pixels.height).first { matches(pixels.color(x: x, y: $0)) }
            }
            guard let fullBleed = top(x: side, where: { $0.red > 200 && $0.green < 60 }),
                  let bar = top(x: center, where: { $0.green > 200 && $0.red < 60 }),
                  let middle = top(x: center, where: { $0.blue > 200 && $0.red < 60 })
            else { return nil }
            return Tops(fullBleed: fullBleed, bar: bar, center: middle)
        }
    }
}
#endif
