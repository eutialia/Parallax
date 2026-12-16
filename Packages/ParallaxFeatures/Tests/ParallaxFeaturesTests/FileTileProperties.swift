import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import Testing

/// How a file-server film's tile counts the minutes left.
@Suite("A file-server film's minutes left")
struct FileTileProperties {
    /// Stops and lengths on and beside whole minutes and whole seconds, as a film's own length
    /// and a stop between frames land.
    private static let stops: [(position: Double, length: Double)] = {
        var random = SeededGenerator(seed: 0xF11E_7111)
        let edges: [Double] = [0, 0.001, 0.5, 0.999, 1, 59, 59.999, 60, 60.001, 60.1, 61, 119.5, 120, 5400, 7199.9]
        let generated = (0..<200).map { _ in
            (Double.random(in: 0...7200, using: &random), Double.random(in: 1...7200, using: &random))
        }
        return edges.flatMap { position in edges.filter { $0 > 0 }.map { (position, $0) } } + generated
    }()

    @Test("A film stopped partway has the minutes left an episode stopped at the same point has", arguments: stops)
    func countsAsEpisodesCount(stop: (position: Double, length: Double)) {
        let episode = UserItemData(
            played: false, playbackPositionTicks: Int64(stop.position * 10_000_000), playCount: 0, isFavorite: false)
        let expected = episode.remainingMinutes(runtime: .seconds(stop.length)) ?? 0
        #expect(FileTile.minutesLeft(stop.position, of: stop.length) == expected)
    }
}
