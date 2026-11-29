import Foundation
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import Testing

@Suite("A share file's URL")
struct ShareFileURLProperties {
    /// URL delimiters, the encoding's own escape, space, brackets and non-Latin letters: what
    /// real release names hold and what could break the URL.
    private static let pieces = ["a", "Film", "#", "?", "%", "%20", " ", "[Grp]", "千と千尋", "é", ":", "@", "&", "+", ";", ".", "..", "mkv"]

    private static func component(_ random: inout SeededGenerator) -> String {
        (0..<Int.random(in: 1...4, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
    }

    @Test("Reading a share file's URL gives back the share and the path it was made from, whatever their characters")
    func parseInvertsMake() throws {
        var random = SeededGenerator(seed: 0x5348_4152)
        for _ in 0..<500 {
            let share = Self.component(&random)
            let path = (0..<Int.random(in: 0...4, using: &random)).map { _ in Self.component(&random) }
                .joined(separator: "/")
            let wrapped = [("", ""), ("/", ""), ("", "/"), ("/", "/")].randomElement(using: &random)!
            let url = ShareFileURL.make(share: share, path: wrapped.0 + path + wrapped.1)
            let parsed = try #require(ShareFileURL.parse(url), "\(share) \(path)")
            #expect(parsed.share == share && parsed.path == path, "\(share) | \(path) → \(url)")
            #expect(url.fragment == nil && url.query == nil)
        }
    }
}
