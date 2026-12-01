import Foundation
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfin
import Testing

/// How a picker lists a server's shares, and what a file server is called, over generated shares,
/// picks and addresses.
@Suite("Share rows and file-server names")
struct FileServerDisplayProperties {
    private static let names = ["Media", "media", "Photos", "Backups", "Old", "Zeta", "Été", "TV Shows"]

    private static let picks: [(live: [OfferedShare], picked: Set<String>)] = {
        var random = SeededGenerator(seed: 0x5A4E_0001)
        return (0..<120).map { _ in
            let live = names.shuffled(using: &random).prefix(Int.random(in: 0...names.count, using: &random))
                .map { OfferedShare(name: $0, comment: Bool.random(using: &random) ? "" : "about \($0)") }
            let picked = Set(names.filter { _ in Int.random(in: 0..<3, using: &random) == 0 })
            return (live, picked)
        }
    }()

    @Test("A picker lists the live shares in their order, then every picked share the server no longer offers, by name",
          arguments: picks)
    func liveSharesThenUnavailableOnes(live: [OfferedShare], picked: Set<String>) {
        let rows = ShareRow.rows(live: live, picked: picked)
        let gone = picked.subtracting(live.map(\.name)).sorted()
        #expect(rows.map(\.name) == live.map(\.name) + gone)
        #expect(rows.filter(\.isUnavailable).map(\.name) == gone)
        #expect(rows.allSatisfy { $0.isSelected == picked.contains($0.name) })
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(rows.filter { !$0.isUnavailable }.map(\.subtitle) == live.map { $0.comment.isEmpty ? nil : $0.comment })
    }

    @Test("The add button counts what is picked, in the singular for one", arguments: 0...12, ["share", "folder"])
    func addTitleCounts(picked: Int, noun: String) {
        let title = ShareRow.addTitle(picked: picked, noun: noun)
        #expect(title.hasPrefix("Add "))
        #expect(title.hasSuffix(noun.capitalized + (picked == 1 ? "" : "s")))
        #expect(title.contains("\(picked)") == (picked > 0))
    }

    private static let addresses: [URL] = {
        let hosts = ["dav.example", "DAV.example", "192.0.2.10", "other.example"]
        let ports = ["", ":8443", ":80"]
        let paths = ["", "/", "/films", "/films/", "/films/noir", "/Films%20%26%20TV/", "/remote.php/dav/files/ana"]
        return hosts.flatMap { host in ports.flatMap { port in paths.compactMap { path in
            WebDAVAddServerModel.url(from: "https://\(host)\(port)\(path)")
        } } }
    }()

    @Test("Two WebDAV addresses that differ are never called the same", arguments: addresses)
    func webDAVNamesTellAddressesApart(_ address: URL) {
        let name = Self.name(address)
        for other in Self.addresses where other != address {
            #expect(Self.name(other) != name, "\(address) and \(other)")
        }
        #expect(!name.contains("://") && !name.hasSuffix("/"))
    }

    private static func name(_ address: URL) -> String {
        FileServerData.webdav(WebDAVServerData(address: address, username: "", folders: [])).displayName
    }

    @Test("A typed SMB host loses only its spaces, an smb:// scheme and trailing slashes, and cleaning it twice is once",
          arguments: ["nas.local", " nas.local ", "smb://nas.local", "SMB://nas.local/", "smb://nas.local//", "192.0.2.10", "smb://", "", "nas/"])
    func smbHostIsCleaned(_ typed: String) {
        let host = SMBAddServerModel.host(from: typed)
        #expect(SMBAddServerModel.host(from: host) == host)
        #expect(!host.lowercased().hasPrefix("smb://") && !host.hasSuffix("/") && host == host.trimmingCharacters(in: .whitespaces))
        #expect(host.isEmpty || typed.lowercased().contains(host.lowercased()))
    }
}
