import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import Testing

@Suite("What a hero band reads and draws")
struct HeroTextProperties {
    private static let cases = 2_000

    @Test("a wide band draws the thumb, else a backdrop, else the poster, and a narrow band the poster; a logo replaces the title only over landscape art, and VoiceOver still reads the title")
    func artworkAndLogo() {
        var random = SeededGenerator(seed: 0x68_6572_6F)
        for _ in 0..<Self.cases {
            func tag(_ name: String) -> ImageTag? { Bool.random(using: &random) ? ImageTag(rawValue: name) : nil }
            let (primary, thumb, backdrop, logo) = (tag("p"), tag("t"), tag("b"), tag("l"))
            let regularWidth = Bool.random(using: &random)
            let item = Item.movie(Movie(
                id: ItemID(rawValue: "m"), title: "Heat", overview: nil, year: nil, runtime: nil,
                communityRating: nil, officialRating: nil, genres: [],
                primaryTag: primary, backdropTags: backdrop.map { [$0] } ?? [], logoTag: logo, thumbTag: thumb,
                dateAdded: nil, userData: UserItemData(played: false, playbackPositionTicks: 0, playCount: 0, isFavorite: false)
            ))

            let art = item.heroArtwork(regularWidth: regularWidth)
            let expected: (ImageTag?, ImageKind) = if !regularWidth {
                (primary, .primary)
            } else if let thumb {
                (thumb, .thumb)
            } else if let backdrop {
                (backdrop, .backdrop(index: 0))
            } else {
                (primary, .primary)
            }
            #expect(art.ref?.tag == expected.0)
            #expect(art.kind == expected.1)

            let text = HeroText(item: item, regularWidth: regularWidth)
            #expect(text.logo?.tag == (expected.1 == .primary ? nil : logo))
            #expect(text.title == "Heat")
        }
    }

    @Test("an overview splits into the paragraphs Jellyfin separated by line breaks, Windows or Unix, dropping blank lines and the spaces, ideographic ones too, around each; the hero runs them into one")
    func paragraphs() {
        var random = SeededGenerator(seed: 0x70_6172_61)
        let words = ["A thief.", "A cop", "東京の夜", "café", "50%", "a\u{3000}b"]
        let edges = ["", " ", "\t", "\u{3000}", "  \u{3000}"]
        let breaks = ["\n", "\r\n", "\n\n", "\n \n", "\r\n\u{3000}\r\n"]
        for _ in 0..<Self.cases {
            let paragraphs = (0..<Int.random(in: 0...4, using: &random)).map { _ in
                (0..<Int.random(in: 1...3, using: &random)).map { _ in words.randomElement(using: &random)! }.joined(separator: " ")
            }
            let text = (Bool.random(using: &random) ? "\n" : "")
                + paragraphs.map { edges.randomElement(using: &random)! + $0 + edges.randomElement(using: &random)! }
                    .joined(separator: breaks.randomElement(using: &random)!)
                + (Bool.random(using: &random) ? "\n" : "")

            #expect(OverviewFormatting.paragraphs(from: text) == paragraphs)
            #expect(OverviewFormatting.heroBlurb(from: text) == paragraphs.joined(separator: " "))
        }
    }
}
