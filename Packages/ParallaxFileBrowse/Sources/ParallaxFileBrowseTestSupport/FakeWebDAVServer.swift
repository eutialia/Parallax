import Foundation
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import os

/// A WebDAV server at the HTTP edge: a tree of folders and files behind one account, answering
/// `PROPFIND`, `HEAD` and ranged `GET` the way the servers it was saved from do. Everything above
/// the edge is the app's own: its `URLSession`, its challenges, its parsing.
public final class FakeWebDAVServer: Sendable {
    /// How the server spells what the protocol leaves open.
    public struct Dialect: Sendable {
        /// The path the account's folders are under, with a slash at each end.
        public var root: String
        /// Whether hrefs escape in `%E6` or `%e6`.
        public var uppercaseHex: Bool
        /// Whether entries carry a `creationdate`.
        public var sendsCreatedDates: Bool

        public init(root: String, uppercaseHex: Bool, sendsCreatedDates: Bool) {
            self.root = root
            self.uppercaseHex = uppercaseHex
            self.sendsCreatedDates = sendsCreatedDates
        }

        public static let apache = Dialect(root: "/dav/", uppercaseHex: false, sendsCreatedDates: true)
        public static let nginx = Dialect(root: "/", uppercaseHex: true, sendsCreatedDates: false)
    }

    private struct Node: Sendable {
        var contents: Data?
        var modified: Date
        var created: Date
        var isFolder: Bool { contents == nil }
    }

    /// How the server answers a ranged `GET`.
    public enum Ranges: Sendable {
        /// With the bytes asked for.
        case honored
        /// With the whole file and a 200, as a server without range support does.
        case ignored
        /// With a 206 whose bytes start at the beginning of the file, whatever was asked.
        case fromTheStart
        /// With a 416 for any range, as though every file were empty.
        case pastTheEnd
    }

    private struct State: Sendable {
        var nodes: [String: Node]
        var password: String
        var ranges = Ranges.honored
        var headHasLength = true
        var isOpen = false
        var replays: [String: Data] = [:]
        var upgradesPlainHTTP = false
        var redirectTarget: URL?
        /// The port the next request is sent on to, nil inside for none written.
        var redirectPort: Int??
        var challenge = #"Basic realm="WebDAV""#
        var failure: StubHTTPTransport.Reply?
        var getCount = 0
    }

    public let dialect: Dialect
    public let username: String
    private let stub = StubHTTPTransport()
    private let state: OSAllocatedUnfairLock<State>

    public init(dialect: Dialect = .apache, username: String = "viewer", password: String = "viewer-pass") {
        self.dialect = dialect
        self.username = username
        let now = Date(timeIntervalSince1970: 1_705_336_200)
        state = OSAllocatedUnfairLock(initialState: State(nodes: ["": Node(contents: nil, modified: now, created: now)], password: password))
        stub.respond { [state, dialect, username] exchange in
            state.withLock { Self.answer(exchange, state: &$0, dialect: dialect, username: username) }
        }
    }

    /// The address a user types for this server.
    public var address: URL {
        URL(string: dialect.root, relativeTo: stub.baseURL)!.absoluteURL
    }

    /// The session configuration that reaches this server, and every other fake one.
    public static var configuration: URLSessionConfiguration { StubHTTPTransport.configuration }

    public func account(password: String? = nil) -> WebDAVAccount {
        WebDAVAccount(address: address, username: username, password: password ?? state.withLock { $0.password })
    }

    /// Every request the server was sent, the refused ones too.
    public var requests: [StubHTTPTransport.Exchange] { stub.exchanges }

    // MARK: - The tree

    /// A folder at `path` under the root, and the folders above it.
    public func addFolder(_ path: String, modified: Date? = nil, created: Date? = nil) {
        state.withLock { state in
            Self.addParents(of: path, to: &state.nodes)
            let date = modified ?? Date(timeIntervalSince1970: 1_705_336_200)
            state.nodes[Self.key(path)] = Node(contents: nil, modified: date, created: created ?? date)
        }
    }

    /// A file at `path` under the root, and the folders above it.
    public func addFile(_ path: String, contents: Data, modified: Date? = nil, created: Date? = nil) {
        state.withLock { state in
            Self.addParents(of: path, to: &state.nodes)
            let date = modified ?? Date(timeIntervalSince1970: 1_705_336_200)
            state.nodes[Self.key(path)] = Node(contents: contents, modified: date, created: created ?? date)
        }
    }

    /// Takes away the file or folder at `path` and everything in it.
    public func remove(_ path: String) {
        let key = Self.key(path)
        state.withLock { state in
            state.nodes = state.nodes.filter { $0.key != key && !$0.key.hasPrefix(key + "/") }
        }
    }

    public func setPassword(_ password: String) {
        state.withLock { $0.password = password }
    }

    public func answerRanges(_ ranges: Ranges) {
        state.withLock { $0.ranges = ranges }
    }

    /// Answers `HEAD` without a `Content-Length`, as a server that streams its answers does.
    public func leaveLengthOffHEAD() {
        state.withLock { $0.headHasLength = false }
    }

    /// Lets in a request that carries no sign-in. One that carries one is still checked, so an
    /// empty Basic pair is refused, as a server with optional sign-in does.
    public func allowAnonymous() {
        state.withLock { $0.isOpen = true }
    }

    /// Answers a listing of the folder at `path` with `body`, a response saved from a real server.
    public func replay(listingOf path: String, with body: Data) {
        state.withLock { $0.replays[Self.key(path)] = body }
    }

    /// Answers a request over plain http with a 301 to the same address over https, as a NAS that
    /// forces https does.
    public func upgradePlainHTTP() {
        state.withLock { $0.upgradesPlainHTTP = true }
    }

    /// Answers the next request with a 302 to the same address with `port` written in it, or none.
    public func redirectOnce(toPort port: Int?) {
        state.withLock { $0.redirectPort = .some(port) }
    }

    /// Answers every request with a 302 to the same path on `other`.
    public func redirectEverything(to other: FakeWebDAVServer) {
        state.withLock { $0.redirectTarget = other.address }
    }

    /// The `WWW-Authenticate` a refused request is answered with. Basic unless set; a server that
    /// asks for anything else refuses Basic credentials too.
    public func challenge(with header: String) {
        state.withLock { $0.challenge = header }
    }

    /// Leaves every request from now on unanswered until `releaseResponses()`, as a server that
    /// stopped answering does.
    public func holdResponses() {
        stub.holdReplies()
    }

    public func releaseResponses() {
        stub.releaseReplies()
    }

    /// How many requests `holdResponses()` has left unanswered so far.
    public var heldResponseCount: Int { stub.heldReplyCount }

    /// How many `GET` reads this server has answered so far.
    public var readCount: Int { state.withLock { $0.getCount } }

    /// Answers every request with `reply` until it is nil again.
    public func failRequests(with reply: StubHTTPTransport.Reply?) {
        state.withLock { $0.failure = reply }
    }

    // MARK: - Answers

    private static func key(_ path: String) -> String {
        path.split(separator: "/").joined(separator: "/")
    }

    private static func addParents(of path: String, to nodes: inout [String: Node]) {
        let components = path.split(separator: "/")
        for end in components.indices.dropLast() {
            let parent = components[...end].joined(separator: "/")
            if nodes[parent] == nil {
                let date = Date(timeIntervalSince1970: 1_705_336_200)
                nodes[parent] = Node(contents: nil, modified: date, created: date)
            }
        }
    }

    private static func answer(
        _ exchange: StubHTTPTransport.Exchange, state: inout State, dialect: Dialect, username: String
    ) -> StubHTTPTransport.Reply {
        if let failure = state.failure { return failure }
        if let target = state.redirectTarget,
           var moved = URLComponents(url: exchange.url, resolvingAgainstBaseURL: false) {
            moved.scheme = target.scheme
            moved.host = target.host()
            moved.port = target.port
            return StubHTTPTransport.Reply(status: 302, headers: ["Location": moved.string ?? ""], body: Data())
        }
        if let port = state.redirectPort {
            state.redirectPort = nil
            var moved = URLComponents(url: exchange.url, resolvingAgainstBaseURL: false)
            moved?.port = port
            return StubHTTPTransport.Reply(status: 302, headers: ["Location": moved?.string ?? ""], body: Data())
        }
        if state.upgradesPlainHTTP, exchange.url.scheme == "http",
           var https = URLComponents(url: exchange.url, resolvingAgainstBaseURL: false) {
            https.scheme = "https"
            return StubHTTPTransport.Reply(status: 301, headers: ["Location": https.string ?? ""], body: Data())
        }
        let expected = "Basic " + Data("\(username):\(state.password)".utf8).base64EncodedString()
        let signedIn = state.isOpen && exchange.headers["Authorization"] == nil
            || exchange.headers["Authorization"] == expected
        guard state.challenge.hasPrefix("Basic"), signedIn else {
            return StubHTTPTransport.Reply(
                status: 401, headers: ["WWW-Authenticate": state.challenge], body: Data())
        }
        let path = exchange.url.path(percentEncoded: false)
        guard path.hasPrefix(dialect.root) || path + "/" == dialect.root else { return reply(404) }
        let key = key(String(path.dropFirst(min(dialect.root.count, path.count))))
        switch exchange.method {
        case "PROPFIND":
            if let replay = state.replays[key] { return reply(207, body: replay, type: "application/xml") }
            guard let node = state.nodes[key] else { return reply(404) }
            let children = node.isFolder && exchange.headers["Depth"] != "0"
                ? state.nodes.filter { parent(of: $0.key) == key && $0.key != key }.sorted { $0.key < $1.key }
                : []
            let body = multistatus([(key, node)] + children.map { ($0.key, $0.value) }, dialect: dialect)
            return reply(207, body: Data(body.utf8), type: "application/xml; charset=utf-8")
        case "HEAD", "GET":
            guard let node = state.nodes[key] else { return reply(404) }
            guard let contents = node.contents else { return reply(200, body: Data("<html></html>".utf8), type: "text/html") }
            if exchange.method == "GET" {
                state.getCount += 1
                return read(contents, range: exchange.headers["Range"], ranges: state.ranges)
            }
            return head(of: contents, withLength: state.headHasLength, ranges: state.ranges)
        default:
            return reply(405)
        }
    }

    private static func head(of contents: Data, withLength: Bool, ranges: Ranges) -> StubHTTPTransport.Reply {
        StubHTTPTransport.Reply(
            status: 200,
            headers: ["Content-Type": "video/x-matroska"]
                .merging(withLength ? ["Content-Length": "\(contents.count)"] : [:]) { $1 }
                .merging(ranges == .ignored ? [:] : ["Accept-Ranges": "bytes"]) { $1 },
            body: Data())
    }

    private static func read(_ contents: Data, range: String?, ranges: Ranges) -> StubHTTPTransport.Reply {
        let size = contents.count
        let whole = StubHTTPTransport.Reply(
            status: 200,
            headers: ["Content-Length": "\(size)", "Content-Type": "video/x-matroska"],
            body: contents)
        guard ranges != .ignored, let range, range.hasPrefix("bytes=") else { return whole }
        let bounds = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let asked = Int(bounds[0]) else { return whole }
        guard asked < size, ranges != .pastTheEnd else {
            return StubHTTPTransport.Reply(status: 416, headers: ["Content-Range": "bytes */\(size)"], body: Data())
        }
        let first = ranges == .fromTheStart ? 0 : asked
        let last = min(Int(bounds[1]).map { $0 - asked + first } ?? size - 1, size - 1)
        let slice = contents.subdata(in: first..<(last + 1))
        return StubHTTPTransport.Reply(
            status: 206,
            headers: ["Content-Range": "bytes \(first)-\(last)/\(size)", "Content-Length": "\(slice.count)",
                      "Content-Type": "video/x-matroska"],
            body: slice)
    }

    private static func parent(of key: String) -> String? {
        guard !key.isEmpty else { return nil }
        return key.split(separator: "/").dropLast().joined(separator: "/")
    }

    private static func reply(_ status: Int, body: Data = Data(), type: String = "text/plain") -> StubHTTPTransport.Reply {
        StubHTTPTransport.Reply(status: status, headers: ["Content-Type": type], body: body)
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func href(_ key: String, isFolder: Bool, dialect: Dialect) -> String {
        let encoded = key.split(separator: "/").map { component in
            let escaped = String(component).addingPercentEncoding(withAllowedCharacters: unreserved) ?? String(component)
            return dialect.uppercaseHex ? escaped : escaped.replacing(/%[0-9A-F]{2}/) { $0.output.lowercased() }
        }.joined(separator: "/")
        return dialect.root + encoded + (isFolder && !encoded.isEmpty ? "/" : "")
    }

    private static func multistatus(_ entries: [(String, Node)], dialect: Dialect) -> String {
        let responses = entries.map { key, node in
            let kind = node.isFolder ? "<D:resourcetype><D:collection/></D:resourcetype>"
                : "<D:resourcetype/><D:getcontentlength>\(node.contents?.count ?? 0)</D:getcontentlength>"
            let created = dialect.sendsCreatedDates
                ? "<D:creationdate>\(node.created.formatted(.iso8601))</D:creationdate>" : ""
            return """
                <D:response><D:href>\(href(key, isFolder: node.isFolder, dialect: dialect))</D:href><D:propstat>\
                <D:prop>\(kind)<D:getlastmodified>\(node.modified.formatted(Date.HTTPFormatStyle()))</D:getlastmodified>\
                \(created)</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
                """
        }
        return #"<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">"#
            + responses.joined() + "</D:multistatus>"
    }
}
