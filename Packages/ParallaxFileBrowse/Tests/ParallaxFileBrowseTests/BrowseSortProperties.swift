import Foundation
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import Testing

/// A folder's order as a function of what is in it, at `BrowseSort.sorted(_:)`.
@Suite("A folder's order")
struct BrowseSortProperties {
    private static let cases = 300
    private static let stems = ["film", "Film", "FILM", "heat", "Heat", "ran", "Ran", "a", "B", "b", "10", "9", "Ä", "ä"]
    private static let days = [nil, 0.0, 1, 2].map { $0.map { Date(timeIntervalSince1970: $0 * 86_400) } }

    /// Unique names that collide when case is ignored, with dates drawn from a few, often equal
    /// or missing, values.
    private static func entries(_ random: inout SeededGenerator) -> [FileEntry] {
        let names = Set((0..<Int.random(in: 0...8, using: &random)).map { _ in
            stems.randomElement(using: &random)! + [".mkv", ".mp4", ".MKV"].randomElement(using: &random)!
        })
        return names.map {
            FileEntry(name: $0, isDirectory: false, size: 1,
                      modifiedAt: days.randomElement(using: &random)!, createdAt: days.randomElement(using: &random)!)
        }
    }

    @Test("a folder is ordered the same whatever order the share lists its entries in, so a new listing gives what a fresh one does")
    func orderIgnoresListingOrder() {
        var random = SeededGenerator(seed: 0x6F_7264)
        for _ in 0..<Self.cases {
            let entries = Self.entries(&random)
            let sort = BrowseSort(field: BrowseSort.Field.allCases.randomElement(using: &random)!,
                                  direction: BrowseSort.Direction.allCases.randomElement(using: &random)!)
            let ordered = sort.sorted(entries)
            #expect(sort.sorted(entries.shuffled(using: &random)).map(\.name) == ordered.map(\.name),
                    "\(sort) of \(entries.map(\.name))")
            #expect(Set(ordered.map(\.name)) == Set(entries.map(\.name)))
        }
    }
}
