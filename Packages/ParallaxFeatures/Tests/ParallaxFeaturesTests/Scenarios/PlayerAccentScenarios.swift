import CoreGraphics
import Foundation
import ImageIO
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing
import UniformTypeIdentifiers

/// The scrub bar's accent: the playing episode's own artwork hue, white until it is known.
@MainActor
@Suite("Player accent", .timeLimit(.minutes(1)))
struct PlayerAccentScenarios {
    private static let tealHue = 0.547
    private static let orangeHue = 0.073

    private func severance() throws -> FakeJellyfinServer {
        FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .artwork(of: "Severance S1E1", try Self.poster(red: 0.10, green: 0.55, blue: 0.75))
            .artwork(of: "Severance S1E2", try Self.poster(red: 0.90, green: 0.45, blue: 0.10))
    }

    @Test("the next episode's bar is white while its poster is on its way, then takes that poster's colour")
    func nextEpisodeStartsWhiteThenTakesItsOwnHue() async throws {
        let den = try severance()
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        #expect(abs(try await Self.firstAccent(of: player, in: world).hue - Self.tealHue) < 0.05)
        try await world.until { player.nextEpisode != nil }
        den.holdResponses(to: .images)

        await player.playNextEpisode()
        try await world.until { den.heldResponseCount == 1 }
        #expect(player.accentHSB == nil)
        den.releaseResponses()

        #expect(abs(try await Self.firstAccent(of: player, in: world).hue - Self.orangeHue) < 0.05)
    }

    @Test("a poster that answers after the next episode started never colours that episode's bar")
    func supersededPosterNeverPaints() async throws {
        let den = try severance()
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        den.holdResponses(to: .images)
        try await world.play("Severance S1E1", on: den)
        let player = try await world.openPlayer()
        try await world.until { player.nextEpisode != nil && den.heldResponseCount == 1 }

        await player.playNextEpisode()
        try await world.until { player.title == "2. Severance S1E2" && world.engine.calls.contains("play") }
        den.releaseResponses()

        #expect(abs(try await Self.firstAccent(of: player, in: world).hue - Self.orangeHue) < 0.05)
    }

    private static func firstAccent(of player: PlayerViewModel, in world: AppWorld) async throws -> AccentHSB {
        try await world.until { player.accentHSB != nil }
        return try #require(player.accentHSB)
    }

    private static func poster(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let side = 64
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try #require(context.makeImage())
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return bytes as Data
    }
}
