import Foundation
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import Testing

/// `WebDAVAddServerModel.url(from:)` over generated addresses: what it keeps and what it drops.
@Suite("A typed WebDAV address")
struct WebDAVAddressProperties {
    private static let typed: [String] = {
        var generator = SeededGenerator(seed: 0x57EB_DA70)
        let schemes = ["", "https://", "http://", "HTTPS://", "Http://"]
        let users = ["", "alice@", "alice:s3cret@"]
        let hosts = ["nas.example", "NAS.Example", "192.0.2.10", "[2001:db8::1]", "dav.example:8443"]
        let paths = ["", "/", "/dav", "/dav/", "/remote.php/dav/files/ana", "/Films%20%26%20TV/"]
        let tails = ["", "?token=1", "#top", "?a=1#b"]
        return (0..<200).map { _ in
            [schemes, users, hosts, paths, tails].map { $0.randomElement(using: &generator)! }.joined()
        }
    }()

    @Test("A normalized address has no user, password, query or fragment, a lowercase scheme and host, and a path that ends in a slash",
          arguments: typed)
    func dropsWhatIsNotTheFolder(_ text: String) throws {
        let url = try #require(WebDAVAddServerModel.url(from: text))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.user == nil && components.password == nil)
        #expect(components.query == nil && components.fragment == nil)
        #expect(components.scheme == components.scheme?.lowercased())
        #expect(components.host == components.host?.lowercased())
        #expect(components.percentEncodedPath.hasSuffix("/"))
        #expect(url.scheme == (text.lowercased().hasPrefix("http://") ? "http" : "https"))
    }

    @Test("Normalizing a normalized address changes nothing", arguments: typed)
    func normalizingTwiceIsOnce(_ text: String) throws {
        let once = try #require(WebDAVAddServerModel.url(from: text))
        #expect(WebDAVAddServerModel.url(from: once.absoluteString) == once)
    }

    @Test("Only http and https with a host are addresses",
          arguments: ["", "   ", "ftp://nas.example/dav", "smb://nas.example/Media", "https://", "file:///Users/ana"])
    func otherTextIsNoAddress(_ text: String) {
        #expect(WebDAVAddServerModel.url(from: text) == nil)
    }
}
