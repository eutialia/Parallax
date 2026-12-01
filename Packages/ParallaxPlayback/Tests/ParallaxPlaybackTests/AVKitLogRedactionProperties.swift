import Foundation
import Testing
import ParallaxCoreTestSupport
@testable import ParallaxPlayback

/// `redactedTail` is the only thing that ever writes an HLS resource URI into a log,
/// and the ApiKey rides in that URI's query — so dropping the query is a security
/// contract, not cosmetics. Exercised over generated Jellyfin-shaped URIs: resource names
/// mixed with the 32-hex and UUID item ids Jellyfin puts mid-path, under a query that carries
/// a secret.
@Suite("AVKitEngine — HLS error-log redaction, properties")
@MainActor
struct AVKitLogRedactionProperties {
    private static let names = ["Videos", "hls1", "main", "47.mp4", "-1.mp4", "master.m3u8", "main.m3u8", "init.mp4", "Audio"]

    private static func hex(_ count: Int, using random: inout SeededGenerator) -> String {
        String((0..<count).map { _ in "0123456789abcdef".randomElement(using: &random)! })
    }

    private static func component(using random: inout SeededGenerator) -> (text: String, isID: Bool) {
        switch Int.random(in: 0..<5, using: &random) {
        case 0: (hex(32, using: &random), true)
        case 1: ([8, 4, 4, 4, 12].map { hex($0, using: &random) }.joined(separator: "-"), true)
        default: (names.randomElement(using: &random)!, false)
        }
    }

    @Test("the tail is the last three resource names of the path, never the query or an item id")
    func tailNamesTheResource() {
        let seed = UInt64(0x7461_696C)
        var random = SeededGenerator(seed: seed)
        for _ in 0..<500 {
            let path = (0..<Int.random(in: 0...7, using: &random)).map { _ in Self.component(using: &random) }
            let secret = Self.hex(24, using: &random)
            let query = Bool.random(using: &random) ? "?ApiKey=\(secret)&PlaySessionId=\(Self.hex(8, using: &random))" : ""
            let trailing = Bool.random(using: &random) ? "/" : ""
            let uri = "https://jf.example.com/" + path.map(\.text).joined(separator: "/") + trailing + query
            let tail = AVKitEngine.redactedTail(of: uri)

            let resources = path.filter { !$0.isID }.map(\.text)
            let expected = resources.isEmpty ? nil : resources.suffix(3).joined(separator: "/")
            #expect(tail == expected, "seed \(seed): \(uri)")
            #expect(tail.map { !$0.contains(secret) && !$0.contains("?") } ?? true, "seed \(seed): \(uri)")
        }
    }
}
