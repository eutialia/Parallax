import ParallaxCore
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import Testing

@Suite("The pictures a movie's or a show's page opens on")
struct DetailHeaderProperties {
    @Test("the backdrop is the title's first one and the poster its own, each absent when the server has none, for a movie and a show alike")
    func pictures() {
        var random = SeededGenerator(seed: 0x64_6574)
        for _ in 0..<500 {
            let backdrops = (0..<Int.random(in: 0...3, using: &random)).map { ImageTag(rawValue: "backdrop-\($0)") }
            let primary = Bool.random(using: &random) ? ImageTag(rawValue: "primary") : nil
            let headers = [
                DetailHeader(movie: LibraryFixtures.movie(primaryTag: primary, backdropTags: backdrops)),
                DetailHeader(series: LibraryFixtures.series(primaryTag: primary, backdropTags: backdrops)),
            ]
            for header in headers {
                let id = header.item.id
                #expect(header.backdrop == backdrops.first.map { ImageRef(itemID: id, kind: .backdrop(index: 0), tag: $0) })
                #expect(header.poster == primary.map { ImageRef(itemID: id, kind: .primary, tag: $0) })
            }
        }
    }
}
