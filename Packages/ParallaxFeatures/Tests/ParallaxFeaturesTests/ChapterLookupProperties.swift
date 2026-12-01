import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import Testing

@Suite("Which chapter a position is in")
struct ChapterLookupProperties {
    private static func chapters(_ random: inout SeededGenerator) -> [Chapter] {
        let starts = (0..<Int.random(in: 0...8, using: &random))
            .map { _ in Double(Int.random(in: 0...10_000, using: &random)) / 4 }
            .sorted()
        return starts.enumerated().map { Chapter(index: $0, name: nil, start: .seconds($1)) }
    }

    @Test("a position belongs to the last chapter starting at or before it, or to the first when it is before every start, unknown, or not a number")
    func lastChapterStartingAtOrBefore() {
        var random = SeededGenerator(seed: 0x6368_6170)
        for _ in 0..<2000 {
            let chapters = Self.chapters(&random)
            let seconds = [Double.random(in: -60...3000, using: &random), .nan, .infinity, -.infinity,
                           chapters.randomElement(using: &random)?.start.fractionalSeconds ?? 0].randomElement(using: &random)!

            let found = PlayerViewModel.chapter(in: chapters, atSeconds: seconds)

            guard let first = chapters.first else {
                #expect(found == nil)
                continue
            }
            let started = chapters.filter { $0.start.fractionalSeconds <= seconds }
            let expected = seconds.isFinite ? started.last ?? first : first
            #expect(found == expected, "\(seconds) s in \(chapters.map(\.start))")
        }
    }
}
