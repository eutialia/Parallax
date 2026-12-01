import Foundation
import Network
import Synchronization
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxJellyfin

/// An HTTP server on loopback that answers every `GET` with an empty item list and every other
/// request with 204, keeps each connection open, and counts the connections and requests made to it.
private final class CountingHTTPServer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "CountingHTTPServer")
    private let accepted = Mutex(0)
    private let answered = Mutex(0)

    var connections: Int { accepted.withLock { $0 } }
    var requests: Int { answered.withLock { $0 } }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = Mutex(false)
            listener.stateUpdateHandler = { [listener] state in
                let outcome: Result<UInt16, any Error>? = switch state {
                case .ready: listener.port.map { .success($0.rawValue) }
                case .failed(let error): .failure(error)
                default: nil
                }
                guard let outcome, resumed.withLock({ defer { $0 = true }; return !$0 }) else { return }
                continuation.resume(with: outcome)
            }
            listener.newConnectionHandler = { [self] connection in
                accepted.withLock { $0 += 1 }
                connection.start(queue: queue)
                answer(connection, pending: Data())
            }
            listener.start(queue: queue)
        }
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    func stop() { listener.cancel() }

    /// Answers each request head as it completes. The requests sent here carry no body past
    /// their head, or one short enough to arrive with it.
    private func answer(_ connection: NWConnection, pending: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [self] data, _, isComplete, error in
            var pending = pending + (data ?? Data())
            let end = Data("\r\n\r\n".utf8)
            while let head = pending.range(of: end) {
                let text = String(decoding: pending[..<head.lowerBound], as: UTF8.self)
                let length = text.split(separator: "\r\n")
                    .first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                guard pending.count >= head.upperBound - pending.startIndex + length else { break }
                pending = Data(pending[(head.upperBound + length)...])
                answered.withLock { $0 += 1 }
                let body = #"{"Items":[],"TotalRecordCount":0}"#
                let reply = text.hasPrefix("GET")
                    ? "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
                    : "HTTP/1.1 204 No Content\r\n\r\n"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
            }
            if isComplete || error != nil { return connection.cancel() }
            answer(connection, pending: pending)
        }
    }
}

@Suite("Jellyfin server connection", .timeLimit(.minutes(1)))
struct ServerConnectionTests {
    @Test("requests to one server, one after another, go over one connection")
    func requestsShareOneConnection() async throws {
        let server = try CountingHTTPServer()
        let url = try await server.start()
        defer { server.stop() }
        let session = JellyfinFixtures.session(id: "s1", token: "tok-1", serverURL: url, userID: "u1")
        let identity = DeviceIdentityProvider(
            client: "Parallax", deviceName: "Tester", version: "1.0",
            settings: JellyfinFixtures.settingsStore().settings)
        let playback = await PlaybackInfoServiceStore(
            clientFactory: DefaultJellyfinPlaybackClientFactory(
                identityProvider: identity, onTokenRejected: { _ in }, sessionConfiguration: .ephemeral),
            clock: TestClock()
        ).service(for: session)
        let library = await LibraryRepositoryStore(
            clientFactory: DefaultJellyfinLibraryClientFactory(
                identityProvider: identity, onTokenRejected: { _ in }, sessionConfiguration: .ephemeral)
        ).repository(for: session)

        for _ in 0..<3 { await playback.pingSession(playSessionID: "ps-1") }
        let (playbackConnections, playbackRequests) = (server.connections, server.requests)
        for _ in 0..<3 { _ = try await library.collections() }

        #expect(playbackConnections == 1)
        #expect(playbackRequests == 3)
        #expect(server.connections - playbackConnections == 1)
        #expect(server.requests - playbackRequests == 3)
    }
}
