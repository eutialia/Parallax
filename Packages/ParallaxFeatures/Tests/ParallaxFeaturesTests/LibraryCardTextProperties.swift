import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import Testing

@Suite("What a Jellyfin library card writes")
struct LibraryCardTextProperties {
    @Test("a library writes its name on its card exactly when it has no banner to carry it")
    func writesTheNameOnlyWithoutABanner() {
        var random = SeededGenerator(seed: 0x6C69_6263)
        let names = ["Films", "Shows", "Home Videos", "アニメ", "A Very Long Library Name That Runs On"]
        for _ in 0..<200 {
            let name = names.randomElement(using: &random)!
            let banner = Bool.random(using: &random) ? ImageTag(rawValue: "banner") : nil
            let entry = LibraryEntry(
                source: makeJellyfinSource("den"),
                collection: LibraryFixtures.collection(name: name, primaryTag: banner))

            let card = LibraryCardText(entry)

            #expect(card.drawnName == (banner == nil ? name : nil))
            #expect(card.accessibilityLabel == name)
        }
    }
}
