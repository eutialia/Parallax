import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxFeatures

/// A server's answer to one user-data write carries defaults for the fields the other write owns,
/// which the fake server cannot send: it always answers with the whole state.
@MainActor
@Suite("A user-data change patches only what its write owns")
struct UserDataChangeProperties {

    private static let cases = 1_000

    private static func userData(_ random: inout SeededGenerator) -> UserItemData {
        let played = Bool.random(using: &random)
        return UserItemData(
            played: played,
            playbackPositionTicks: Bool.random(using: &random) ? 0 : Int64.random(in: 1...9_000_000_000, using: &random),
            playCount: played ? Int.random(in: 1...4, using: &random) : 0,
            isFavorite: Bool.random(using: &random),
            lastPlayedDate: Bool.random(using: &random) ? nil : Date(timeIntervalSince1970: Double(Int.random(in: 0...1_000_000, using: &random)))
        )
    }

    @Test("a favorite write moves only the heart, a played write moves everything but it, and only a favorite write can unfavorite")
    func scopedToTheWrite() {
        var random = SeededGenerator(seed: 0x75_6464)
        for _ in 0..<Self.cases {
            let existing = Self.userData(&random), payload = Self.userData(&random)
            let favorite = UserDataActions.Change(itemID: ItemID(rawValue: "a"), source: testJellyfinSource, userData: payload, operation: .favorite)
            let played = UserDataActions.Change(itemID: ItemID(rawValue: "a"), source: testJellyfinSource, userData: payload, operation: .played)

            #expect(favorite.merged(into: existing) == existing.withFavorite(payload.isFavorite))
            #expect(played.merged(into: existing) == payload.withFavorite(existing.isFavorite))
            #expect(favorite.unfavorited == !payload.isFavorite)
            #expect(!played.unfavorited)
        }
    }
}
