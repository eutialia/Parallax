import Foundation
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxSubtitles

/// Subtitle URLs as a Jellyfin server and a share hand them over: dotted folder names, spaces
/// and CJK in the path, and an authentication query.
@Suite("WebVTT fallback URL", .timeLimit(.minutes(1)))
struct SubtitleDisplayProperties {

    private static let cases = 500

    private static let folders = ["Videos", "1f2e", "Subtitles", "3", "Film.2024", "with space", "字幕", "a.b.c", "%2F"]
    private static let names = ["Stream", "film", "Film.2024.1080p", "片名", "with space"]
    private static let extensions = ["ass", "ssa", "ASS", "srt", "vtt", ""]
    private static let queryValues = ["k", "a&b", "x=y", "?", "/", "é", "", "%41"]

    private static func url(_ random: inout SeededGenerator) -> (url: URL, folders: [String], file: String)? {
        let folders = (0..<Int.random(in: 0...4, using: &random)).map { _ in Self.folders.randomElement(using: &random)! }
        let name = names.randomElement(using: &random)!
        let ext = extensions.randomElement(using: &random)!
        var components = URLComponents()
        components.scheme = ["https", "http", "smb"].randomElement(using: &random)!
        components.host = "media.example"
        components.port = Bool.random(using: &random) ? 8096 : nil
        let file = ext.isEmpty ? name : "\(name).\(ext)"
        components.path = "/" + (folders + [file]).joined(separator: "/")
        let items = (0..<Int.random(in: 0...3, using: &random)).map { index in
            URLQueryItem(name: ["api_key", "MediaSourceId", "x"][index], value: queryValues.randomElement(using: &random)!)
        }
        components.queryItems = items.isEmpty ? nil : items
        components.fragment = Int.random(in: 0..<4, using: &random) == 0 ? "t=1" : nil
        guard let url = components.url else { return nil }
        return (url, folders, file)
    }

    @Test("a refused document's WebVTT fallback is its URL with the file name's last dotted part made vtt, and a file name with no dot has none")
    func onlyTheExtensionChanges() throws {
        var random = SeededGenerator(seed: 0x76_7474)
        for run in 0..<Self.cases {
            guard let generated = Self.url(&random) else { continue }

            let fallback = SubtitleDisplay.vttFallbackURL(for: generated.url)

            let context = "run \(run): \(generated.url)"
            guard let dot = generated.file.lastIndex(of: ".") else {
                #expect(fallback == nil, "\(context)")
                continue
            }
            let before = try #require(URLComponents(url: generated.url, resolvingAgainstBaseURL: false))
            let after = try #require(fallback.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }, "\(context)")
            #expect(after.scheme == before.scheme && after.host == before.host && after.port == before.port, "\(context)")
            #expect(after.percentEncodedQuery == before.percentEncodedQuery && after.fragment == before.fragment, "\(context)")
            let file = generated.file[..<dot] + ".vtt"
            #expect(after.path == "/" + (generated.folders + [String(file)]).joined(separator: "/"), "\(context): \(after.path)")
        }
    }
}
