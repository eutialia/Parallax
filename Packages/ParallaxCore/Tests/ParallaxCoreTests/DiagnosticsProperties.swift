import Foundation
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxCore

/// The retained log's pure decisions: which records it keeps, whether a session crashed, what a
/// browser gets from the tvOS handoff, and what a path turns into before it is written.
@Suite("What the diagnostics log keeps, recognises, serves and hides")
struct DiagnosticsProperties {
    private static let runs = 400

    /// The floor keeps a scrolling wall of info from evicting a crash.
    @Test("a record is kept exactly when it is notice or above")
    func retainedLevels() {
        for level in DiagnosticsLevel.allCases {
            let expected = switch level {
            case .debug, .info: false
            case .notice, .error, .fault: true
            }
            #expect(level.isRetained == expected, "\(level)")
        }
    }

    private static let ordinaryLines = [
        "[+  0.001] N [AppLifecycle] main launch", "0   Parallax  0x00000001 main + 4", "", "   ",
        "*** PARALLAX ***", "CRASH", "signal=SIGSEGV", "[+ 12.400] E [Player] stalled",
    ]

    /// The Diagnostics list has one line of room for why a session ended.
    @Test("a session crashed exactly when a line holds the crash marker, and its summary is the first such line")
    func crashSummaries() {
        var random = SeededGenerator(seed: 0xC4A5)
        for _ in 0..<Self.runs {
            var lines = (0..<Int.random(in: 0...12, using: &random)).map { _ in Gen.pick(Self.ordinaryLines, &random) }
            for _ in 0..<Int.random(in: 0...2, using: &random) {
                let marked = "\(Gen.pick(["", "  "], &random))\(CrashSentinel.crashMarker) signal=SIG\(Gen.pick(["SEGV", "ABRT", "BUS"], &random)) code=\(Int.random(in: 0...9, using: &random))"
                let at = Int.random(in: 0...lines.count, using: &random)
                lines.insert(marked, at: at)
            }
            let first = lines.first { $0.contains(CrashSentinel.crashMarker) }
            let text = lines.joined(separator: Gen.pick(["\n", "\n\n"], &random)) + Gen.pick(["", "\n"], &random)
            #expect(DiagnosticsLog.crashSummary(in: text) == first, "\(text)")
        }
    }

    private struct Answer {
        let status: String
        let fields: [String: String]
        let body: Data
    }

    private static func parse(_ response: Data) throws -> Answer {
        let separator = Data("\r\n\r\n".utf8)
        let end = try #require(response.range(of: separator))
        let head = String(decoding: response[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let status = try #require(head.first?.split(separator: " ", maxSplits: 1).last.map(String.init))
        let fields = Dictionary(head.dropFirst().map { line in
            let pair = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return (pair[0], pair.count > 1 ? pair[1] : "")
        }, uniquingKeysWith: { $1 })
        return Answer(status: status, fields: fields, body: Data(response[end.upperBound...]))
    }

    /// The log carries host and share names, so a device that never saw the screen must not guess
    /// its way in; a browser's own trailing slash, query string and favicon fetch must not break it.
    @Test("only GET or HEAD of the token path, with or without a trailing slash or query, is served; a write is refused, a malformed line is a bad request, anything else is not found")
    func handoffResponses() throws {
        var random = SeededGenerator(seed: 0x4A0D)
        let token = "tok\(Int.random(in: 0...9999, using: &random))"
        let payload = Data("PAYLOAD-\(token)".utf8)
        let nearMisses = ["/", "/favicon.ico", "/\(token.uppercased())", "/\(token)x", "/x\(token)", "/\(token)/log.txt", "//\(token)", "\(token)"]
        for _ in 0..<Self.runs {
            let method = Gen.pick(["GET", "get", "HEAD", "Head", "POST", "PUT", "DELETE", "OPTIONS"], &random)
            let isToken = Bool.random(using: &random)
            let path = isToken
                ? "/\(token)\(Gen.pick(["", "/"], &random))\(Gen.pick(["", "?utm=x", "?a=1&b=2"], &random))"
                : Gen.pick(nearMisses, &random)
            let malformed = Int.random(in: 0..<6, using: &random) == 0
            let line = malformed ? Gen.pick(["GARBAGE", "", " ", method], &random) : "\(method) \(path) HTTP/1.1"
            let head = "\(line)\r\nHost: tv.local\r\n\r\n"
            let name = Gen.pick(["log.txt", "evil\"\r\nX-Injected: 1.txt"], &random)
            let answer = try Self.parse(DiagnosticsHandoffServer.response(for: head, fileName: name, payload: payload, token: token))

            let verb = method.uppercased()
            let expected = malformed ? "400 Bad Request"
                : !["GET", "HEAD"].contains(verb) ? "405 Method Not Allowed"
                : isToken ? "200 OK" : "404 Not Found"
            #expect(answer.status == expected, "\(line)")
            #expect(answer.fields["X-Injected"] == nil && answer.fields["Connection"] == "close")
            if expected == "200 OK" {
                #expect(answer.fields["Content-Length"] == "\(payload.count)" && answer.fields["Cache-Control"] == "no-store")
                #expect(answer.body == (verb == "GET" ? payload : Data()), "\(line)")
            } else {
                #expect(answer.body.isEmpty && answer.fields["Content-Length"] == "0", "\(line)")
            }
        }
    }

    private static let names = ["Anime", "Series", "Season 1", "[Group] Some Series [01-13][WebRip 1080p]", "Movies", "Shows", "Extras", "é"]

    /// Depth says how far into a share a listing went; the names would say what the user watches.
    @Test("a path keeps only its depth and a digest equal for equal paths, and one with no component is left as it is")
    func redaction() {
        var random = SeededGenerator(seed: 0x9EDA)
        for _ in 0..<Self.runs {
            let components = (0..<Int.random(in: 0...4, using: &random)).map { _ in Gen.pick(Self.names, &random) }
            let separator = Gen.pick(["/", "\\"], &random)
            let path = (Bool.random(using: &random) ? separator : "") + components.joined(separator: separator)
                + (Bool.random(using: &random) ? separator : "")
            let redacted = DiagnosticsRedaction.path(path)
            guard !components.isEmpty else {
                #expect(redacted == path)
                continue
            }
            #expect(redacted.hasPrefix("/…\(components.count)#") && redacted.count == "/…\(components.count)#".count + 4, "\(redacted)")
            for component in components { #expect(redacted.contains(component) == false, "\(path) → \(redacted)") }
            #expect(DiagnosticsRedaction.path(path) == redacted)
        }
    }

    /// Four hex characters tell a session's few paths apart almost always, not always: two paths
    /// at one depth collide once in 65,536 launches. The salt changes per launch so a digest in one
    /// exported file matches nothing in another, which holds just as often.
    @Test("under almost every launch's salt a session's paths read apart, and a path's digest in one launch matches the next launch's almost never")
    func redactionSalt() {
        var random = SeededGenerator(seed: 0x5A17)
        let session = ["/Movies", "/Shows", "/Anime/Series", "/Anime/Series/Extras", "/Anime/Series/Season 1"]
        let launches = (0..<4000).map { _ in UInt64.random(in: .min ... .max, using: &random) }
        let blurred = launches.filter { salt in
            Set(session.map { DiagnosticsRedaction.path($0, salt: salt) }).count < session.count
        }
        let linked = zip(launches, launches.dropFirst()).filter { this, next in
            DiagnosticsRedaction.path("/Movies", salt: this) == DiagnosticsRedaction.path("/Movies", salt: next)
        }
        #expect(blurred.count <= 2, "\(blurred.count) of \(launches.count)")
        #expect(linked.count <= 2, "\(linked.count) of \(launches.count - 1)")
    }
}
