import Foundation
@testable import ParallaxFeatures
import Testing

/// What a typed Jellyfin address is taken to mean, over generated addresses.
@Suite("A typed Jellyfin address")
struct LoginAddressProperties {
    private static let typed: [String] = {
        let schemes = ["", "https://", "http://", "HTTPS://", "Http://"]
        let hosts = ["demo.jellyfin.org", "192.0.2.10", "jellyfin.example", "[2001:db8::1]"]
        let ports = ["", ":8096", ":443"]
        let paths = ["", "/", "/stable", "/jellyfin/web", "/Media%20Server"]
        let pads = ["", " ", "\n", " \t"]
        return schemes.flatMap { scheme in hosts.flatMap { host in ports.flatMap { port in paths.flatMap { path in
            pads.map { "\($0)\(scheme)\(host)\(port)\(path)\($0)" }
        } } } }
    }()

    @Test("An address names a host, keeps its port and path, and gains https only when it names no scheme",
          arguments: typed)
    func keepsWhatWasTyped(_ text: String) throws {
        let url = try #require(LoginViewModel.normalize(text))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let namedScheme = trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://")
        #expect(url.host() != nil)
        #expect(namedScheme ? url.absoluteString == trimmed : url.absoluteString == "https://" + trimmed)
        #expect(LoginViewModel.normalize(url.absoluteString) == url)
    }

    @Test("Nothing, or only spaces, is no address", arguments: ["", " ", "\n\t", "https://", "http:// "])
    func blankIsNoAddress(_ text: String) {
        #expect(LoginViewModel.normalize(text) == nil)
    }
}
