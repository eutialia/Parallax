import ParallaxCore
import ParallaxCoreTestSupport
import Testing

@Suite("The Home hero's fact line")
struct HeroMetadataLineProperties {

    private static let cases = 2_000

    @Test("a movie's line is its year and whole minutes, a runtime under a minute drops out, and the minutes match the detail page's")
    func movieLine() {
        var random = SeededGenerator(seed: 0x68_726F)
        for _ in 0..<Self.cases {
            let year = Bool.random(using: &random) ? nil : Int.random(in: 1920...2030, using: &random)
            let seconds: Int? = switch Int.random(in: 0..<4, using: &random) {
            case 0: nil
            case 1: Int.random(in: 0..<60, using: &random)
            default: Int.random(in: 60...20_000, using: &random)
            }
            let movie = makeMovie("m", year: year, runtime: seconds.map { .seconds($0) })
            let minutes = seconds.map { $0 / 60 }.flatMap { $0 > 0 ? "\($0) min" : nil }
            let parts = [year.map(String.init), minutes].compactMap(\.self)

            #expect(Item.movie(movie).heroMetadataLine == (parts.isEmpty ? nil : parts.joined(separator: " · ")))
            #expect(minutes == nil || DetailMetadata(movie: movie).textParts.contains(minutes!))
        }
    }
}
