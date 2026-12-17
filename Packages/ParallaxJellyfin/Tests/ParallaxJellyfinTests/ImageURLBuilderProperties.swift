import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxJellyfin
import Testing

@Suite("Where an image is fetched from")
struct ImageURLBuilderProperties {
    /// Servers at a root, behind a reverse proxy's subpath with and without a trailing slash, on a
    /// port, and under a prefix that is itself escaped.
    private static let servers = [
        "https://j.example.com", "https://j.example.com/", "https://host.example.com/jellyfin",
        "https://host.example.com/jellyfin/", "http://media.example.com:8096", "https://h.example.com/a/b/",
        "https://h.example.com/my%20jelly",
    ].map { URL(string: $0)! }

    /// Item ids are unconstrained strings: separators, escapes and letters outside ASCII.
    private static let idPieces = [
        "a", "Z", "0", "-", "_", ".", "~", " ", "?", "#", "/", "%", "&", "=", "+", ";", ":", "@", "!", "$",
        "'", "(", ")", "*", ",", "[", "]", "п", "é", "😀", "%2F", "%20", "..",
    ]

    private static func id(_ random: inout SeededGenerator) -> String {
        Bool.random(using: &random)
            ? (0..<32).map { _ in String(Int.random(in: 0..<16, using: &random), radix: 16) }.joined()
            : (0..<Int.random(in: 1...10, using: &random)).map { _ in Gen.pick(idPieces, &random) }.joined()
    }

    private static func kind(_ random: inout SeededGenerator) -> ImageKind {
        Gen.pick([.primary, .logo, .thumb, .banner, .art, .disc, .backdrop(index: 0), .backdrop(index: 1),
                  .backdrop(index: 2), .backdrop(index: 99), .backdrop(index: -1),
                  .chapter(index: 0), .chapter(index: 1), .chapter(index: 41)], &random)
    }

    private static func wireSegments(_ kind: ImageKind) -> [String] {
        switch kind {
        case .primary: ["Primary"]
        case .backdrop(let index): ["Backdrop", String(index)]
        case .logo: ["Logo"]
        case .thumb: ["Thumb"]
        case .banner: ["Banner"]
        case .art: ["Art"]
        case .disc: ["Disc"]
        case .chapter(let index): ["Chapter", String(index)]
        }
    }

    /// What a path segment may carry as itself; everything else is escaped as its UTF-8 bytes.
    private static let segmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    private static func escaped(_ id: String) -> String {
        id.unicodeScalars.map { scalar in
            segmentAllowed.contains(scalar)
                ? String(scalar)
                : String(scalar).utf8.map { "%" + ($0 < 16 ? "0" : "") + String($0, radix: 16, uppercase: true) }.joined()
        }.joined()
    }

    struct Request {
        let server: URL
        let ref: ImageRef
        let maxWidth: Int?
        let maxHeight: Int?
        let quality: Int?

        var url: URL? {
            if let quality {
                ImageURLBuilder.url(serverURL: server, ref: ref, maxWidth: maxWidth, maxHeight: maxHeight, quality: quality)
            } else {
                ImageURLBuilder.url(serverURL: server, ref: ref, maxWidth: maxWidth, maxHeight: maxHeight)
            }
        }
    }

    private static func requests(seed: UInt64) -> [Request] {
        var random = SeededGenerator(seed: seed)
        return (0..<1_500).map { _ in
            Request(
                server: Gen.pick(servers, &random),
                ref: ImageRef(itemID: ItemID(rawValue: id(&random)), kind: kind(&random),
                              tag: ImageTag(rawValue: String(UInt64.random(in: 0...UInt64.max, using: &random), radix: 16))),
                maxWidth: Gen.maybe(Gen.pick([0, 1, 400, 1_920, 4_096], &random), &random),
                maxHeight: Gen.maybe(Gen.pick([0, 1, 600, 1_080, 2_160], &random), &random),
                quality: Gen.maybe(Gen.pick([1, 50, 100], &random), &random)
            )
        }
    }

    /// Escaping the id and then handing it to a setter that escapes again sends `%253F` for a `?`,
    /// asking the server for an item whose id holds the escape itself.
    @Test("an image is fetched under the server's own path, the id escaped once as one segment, then the kind and a backdrop's index")
    func path() throws {
        for request in Self.requests(seed: 0x1A6E) {
            let url = try #require(request.url)
            let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let server = try #require(URLComponents(url: request.server, resolvingAgainstBaseURL: false))
            let prefix = server.percentEncodedPath.hasSuffix("/")
                ? String(server.percentEncodedPath.dropLast()) : server.percentEncodedPath
            let id = request.ref.itemID.rawValue

            #expect(components.scheme == server.scheme && components.host == server.host && components.port == server.port)
            #expect(components.percentEncodedPath
                == ([prefix, "Items", Self.escaped(id), "Images"] + Self.wireSegments(request.ref.kind)).joined(separator: "/"),
                    "\(id)")
            #expect(components.path.hasSuffix("/Items/\(id)/Images/" + Self.wireSegments(request.ref.kind).joined(separator: "/")))
            #expect(components.fragment == nil)
        }
    }

    /// An omitted size hint drops its parameter: an empty one is read by the server as zero.
    @Test("the query is the tag and quality, then each size hint given, and nothing else")
    func query() throws {
        for request in Self.requests(seed: 0x9E7A) {
            let url = try #require(request.url)
            let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let quality = request.quality ?? ImageURLBuilder.defaultQuality
            #expect(items == [
                URLQueryItem(name: "tag", value: request.ref.tag.rawValue),
                URLQueryItem(name: "quality", value: String(quality)),
            ] + [("maxWidth", request.maxWidth), ("maxHeight", request.maxHeight)].compactMap { name, value in
                value.map { URLQueryItem(name: name, value: String($0)) }
            })
        }
    }
}
