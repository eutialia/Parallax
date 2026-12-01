import ParallaxCoreTestSupport
import ParallaxFeatures
import Testing

@Suite("A detail page's ledger")
struct DetailInfoProperties {
    private static let cases = 2_000

    private static func prose(_ random: inout SeededGenerator) -> String? {
        switch Int.random(in: 0..<4, using: &random) {
        case 0: nil
        case 1: ["", " ", "\n", " \n\t "].randomElement(using: &random)
        default: ["A thief.", "  A cop.\n", "東京"].randomElement(using: &random)
        }
    }

    private static func names(_ random: inout SeededGenerator) -> [String] {
        Array(["Ana", "Bo", "Cy", "Dee"].shuffled(using: &random).prefix(Int.random(in: 0...3, using: &random)))
    }

    private static func shown(_ text: String?) -> String? {
        text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    @Test("the section shows when any prose or list has something in it; the ledger keeps Genres as chips then Director, Studios and Cast & Crew as text, dropping the empty ones; the prose column drops out only on a phone with no prose, and stands in a placeholder only when there is none")
    func ledger() {
        var random = SeededGenerator(seed: 0x6C_6564_6765)
        for _ in 0..<Self.cases {
            let (tagline, overview) = (Self.prose(&random), Self.prose(&random))
            let lists = (0..<4).map { _ in Self.names(&random) }
            let info = DetailInfo(
                title: "Heat", tagline: tagline, overview: overview,
                genres: lists[0], directors: lists[1], studios: lists[2], castAndCrew: lists[3]
            )
            let hasProse = Self.shown(tagline) != nil || Self.shown(overview) != nil

            #expect(info.hasContent == (hasProse || lists.contains { !$0.isEmpty }))

            let expected = zip(["Genres", "Director", "Studios", "Cast & Crew"], lists).filter { !$0.1.isEmpty }
            #expect(info.fields.map(\.label) == expected.map(\.0))
            #expect(info.fields.map(\.values) == expected.map(\.1))
            #expect(info.fields.allSatisfy { $0.presentation == ($0.label == "Genres" ? .chips : .text) })

            for compact in [true, false] {
                let column = info.overviewColumn(compact: compact)
                if compact && !hasProse {
                    #expect(column == nil)
                    continue
                }
                #expect(column?.tagline == Self.shown(tagline))
                #expect(column?.overview == Self.shown(overview))
                #expect(column?.placeholder == (hasProse ? nil : "No overview available"))
            }
        }
    }
}
