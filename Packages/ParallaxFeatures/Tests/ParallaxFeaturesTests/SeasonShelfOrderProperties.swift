import ParallaxCore
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxFeatures

@Suite("The order of a series page's season shelves")
struct SeasonShelfOrderProperties {
    private static let cases = 2_000

    @Test("every season keeps its shelf, Specials come after every numbered or unnumbered season, and each group keeps the server's order")
    func specialsComeLast() {
        var random = SeededGenerator(seed: 0x73_6561_736F)
        for _ in 0..<Self.cases {
            let seasons = (0..<Int.random(in: 0...8, using: &random)).map { position in
                LibraryFixtures.season(
                    id: "s\(position)",
                    indexNumber: [nil, 0, 0, 1, 2, 3, 2024].randomElement(using: &random)!
                )
            }
            let ordered = SeriesDetailViewModel.shelfOrder(seasons)

            let isSpecial = { (season: Season) in season.indexNumber == 0 }
            #expect(ordered.filter { !isSpecial($0) } == seasons.filter { !isSpecial($0) })
            #expect(ordered.filter(isSpecial) == seasons.filter(isSpecial))
            #expect(ordered.count == seasons.count)
            #expect(ordered.drop { !isSpecial($0) }.allSatisfy(isSpecial))
        }
    }
}
