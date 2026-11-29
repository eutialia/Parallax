import Foundation
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import Testing

@Suite("A WebDAV name", .timeLimit(.minutes(1)))
struct WebDAVNameProperties {
    /// URL delimiters, the encoding's own escape, space, brackets and non-Latin letters.
    private static let pieces = ["a", "Film", "#", "?", "%", "%20", "%e6", " ", "[Grp]", "千と千尋", "é", ":", "@", "&", "+", ";", ".", "mkv", "<b>"]

    private static func name(_ random: inout SeededGenerator) -> String {
        let name = (0..<Int.random(in: 1...4, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
        return name == "." ? "a." : name
    }

    private static func date(_ random: inout SeededGenerator) -> Date {
        Date(timeIntervalSince1970: TimeInterval(Int.random(in: 631_152_000...2_208_988_800, using: &random)))
    }

    @Test("A file listed by a WebDAV server keeps its name and dates, and opens by that name, whatever its characters")
    func namesAndDatesSurviveTheServer() async throws {
        var random = SeededGenerator(seed: 0x5744_4156)
        let connections = WebDAVConnections(configuration: FakeWebDAVServer.configuration)
        for dialect in [FakeWebDAVServer.Dialect.apache, .nginx] {
            let server = FakeWebDAVServer(dialect: dialect)
            let picked = Self.name(&random)
            let share = connections.share(server.account(), folder: picked)
            for index in 0..<100 {
                let folder = "\(index) \(Self.name(&random))"
                let file = Self.name(&random)
                let (modified, created) = (Self.date(&random), Self.date(&random))
                let contents = Data("\(folder)/\(file)".utf8)
                server.addFile("\(picked)/\(folder)/\(file)", contents: contents, modified: modified, created: created)

                let entries = try await share.list(folder)
                let opened = share.open("\(folder)/\(file)")
                let read = try await opened.read(offset: 0, length: 4096)
                await opened.close()

                let entry = try #require(entries.first, "\(picked) | \(folder) | \(file)")
                #expect(entries.count == 1)
                #expect(entry.name == file && !entry.isDirectory && entry.size == Int64(contents.count))
                #expect(entry.modifiedAt == modified)
                #expect(entry.createdAt == (dialect.sendsCreatedDates ? created : nil))
                #expect(read == contents, "\(picked) | \(folder) | \(file)")
            }
        }
    }
}
