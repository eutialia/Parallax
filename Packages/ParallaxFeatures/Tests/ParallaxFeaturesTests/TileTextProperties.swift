import ParallaxCoreTestSupport
import ParallaxFeatures
import Testing

@Suite("What a poster tile reads")
struct TileTextProperties {
    private static let cases = 1_000

    @Test("a poster draws no text on or under its art, and VoiceOver reads its title alone")
    func posterLeavesItsTitleToVoiceOver() {
        var random = SeededGenerator(seed: 0x706F_7374)
        let words = ["Heat", "", "The Bear", "Ran", " ", "S1 · E2", "Alien, Director's Cut"]
        for _ in 0..<Self.cases {
            let title = (0..<Int.random(in: 1...3, using: &random))
                .map { _ in words.randomElement(using: &random)! }.joined(separator: " ")

            let poster = TileText.poster(title)

            #expect(poster.title == title)
            #expect(!poster.showsTitleUnderArt)
            #expect(!poster.titleIsFileName)
            #expect(poster.line == nil)
            #expect(poster.footer == nil)
            #expect(poster.accessibilityLabel == title)
        }
    }
}
