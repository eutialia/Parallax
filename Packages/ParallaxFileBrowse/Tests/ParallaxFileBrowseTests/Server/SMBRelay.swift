import Foundation
import Network
import Synchronization

/// A TCP forwarder between a case and the Samba server. It is where a case does what a network
/// does to an SMB connection: hold a reply, drop every socket, accept and forward nothing. It also
/// reads the SMB2 headers that pass, so a case can count sign-ins, opens and reads.
final class SMBRelay: Sendable {
    /// What crossed the relay since it started.
    struct Traffic: Sendable {
        /// TCP connections the client opened. The client signs in once per connection.
        var connections = 0
        /// Connections the client closed itself.
        var closedByClient = 0
        /// SMB2 requests the client sent, by command.
        var requests: [SMBCommand: Int] = [:]

        func count(_ command: SMBCommand) -> Int { requests[command, default: 0] }
    }

    enum SMBCommand: UInt16, Sendable {
        case negotiate = 0, sessionSetup = 1, logoff = 2, treeConnect = 3, treeDisconnect = 4
        case create = 5, close = 6, flush = 7, read = 8, write = 9, lock = 10, ioctl = 11
        case cancel = 12, echo = 13, queryDirectory = 14, changeNotify = 15, queryInfo = 16
        case setInfo = 17, oplockBreak = 18
        /// A message whose header the relay cannot read, because the session encrypts.
        case sealed = 0xFFFF
    }

    private struct Pair {
        let client: NWConnection
        let server: NWConnection?
    }

    private struct State {
        var traffic = Traffic()
        var pairs: [Int: Pair] = [:]
        var nextID = 0
        var reachesServer = true
        var holdsReplies = false
        var heldReplies: [(pair: Int, bytes: Data)] = []
        var unparsed: [Int: Data] = [:]
    }

    private let state = Mutex(State())
    private let listener: NWListener
    private let upstream: NWEndpoint
    private let queue = DispatchQueue(label: "SMBRelay")
    let port: Int

    struct NeverListened: Error {}

    private init(listener: NWListener, upstream: NWEndpoint, port: Int) {
        self.listener = listener
        self.upstream = upstream
        self.port = port
    }

    /// A relay on a free loopback port, forwarding to `upstreamPort` on this machine.
    static func start(upstreamPort: Int) async throws -> SMBRelay {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "SMBRelay.start")
        let resumed = Mutex(false)
        let port: Int = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { newState in
                let first = resumed.withLock { done in defer { done = true }; return !done }
                switch newState {
                case .ready:
                    guard first else { return }
                    if let port = listener.port { continuation.resume(returning: Int(port.rawValue)) }
                    else { continuation.resume(throwing: NeverListened()) }
                case .failed(let error):
                    guard first else { return }
                    continuation.resume(throwing: error)
                case .cancelled:
                    guard first else { return }
                    continuation.resume(throwing: NeverListened())
                default:
                    resumed.withLock { $0 = false }
                }
            }
            // The accept handler is replaced below, once the relay exists to own the pairs.
            listener.newConnectionHandler = { $0.cancel() }
            listener.start(queue: queue)
        }
        let relay = SMBRelay(
            listener: listener,
            upstream: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(upstreamPort))!),
            port: port
        )
        listener.newConnectionHandler = { [relay] in relay.accept($0) }
        return relay
    }

    deinit {
        listener.cancel()
        let pairs = state.withLock { $0.pairs.values.map { $0 } }
        for pair in pairs {
            pair.client.forceCancel()
            pair.server?.forceCancel()
        }
    }

    var traffic: Traffic { state.withLock { $0.traffic } }

    /// The host string a case signs in to, as a user would type a server on another port.
    var host: String { "127.0.0.1:\(port)" }

    /// From now on a new connection is accepted and nothing it sends reaches the server.
    func stopReachingServer() {
        state.withLock { $0.reachesServer = false }
    }

    /// From now on the server's bytes stop at the relay, until `releaseReplies`.
    func holdReplies() {
        state.withLock { $0.holdsReplies = true }
    }

    /// Sends every held byte on, in the order it arrived, and stops holding.
    func releaseReplies() {
        state.withLock { state in
            state.holdsReplies = false
            for held in state.heldReplies {
                state.pairs[held.pair]?.client.send(content: held.bytes, completion: .contentProcessed { _ in })
            }
            state.heldReplies = []
        }
    }

    /// Drops every open connection, as a network that went away does.
    func resetConnections() {
        let pairs = state.withLock { state in
            defer { state.pairs = [:]; state.heldReplies = []; state.unparsed = [:] }
            return state.pairs.values.map { $0 }
        }
        for pair in pairs {
            pair.client.forceCancel()
            pair.server?.forceCancel()
        }
    }

    private func accept(_ client: NWConnection) {
        let (id, server): (Int, NWConnection?) = state.withLock { state in
            let id = state.nextID
            state.nextID += 1
            state.traffic.connections += 1
            let server = state.reachesServer ? NWConnection(to: upstream, using: .tcp) : nil
            state.pairs[id] = Pair(client: client, server: server)
            return (id, server)
        }
        client.start(queue: queue)
        server?.start(queue: queue)
        pumpFromClient(id, client: client, server: server)
        if let server { pumpFromServer(id, client: client, server: server) }
    }

    private func pumpFromClient(_ id: Int, client: NWConnection, server: NWConnection?) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] bytes, _, finished, error in
            guard let self else { return }
            if let bytes, !bytes.isEmpty {
                self.count(bytes, from: id)
                server?.send(content: bytes, completion: .contentProcessed { _ in })
            }
            if finished || error != nil {
                let wasOpen = self.state.withLock { state in
                    guard state.pairs.removeValue(forKey: id) != nil else { return false }
                    // Only an orderly end is the client's own close; a reset from here is not.
                    if finished, error == nil { state.traffic.closedByClient += 1 }
                    return true
                }
                if wasOpen {
                    server?.cancel()
                    client.cancel()
                }
                return
            }
            self.pumpFromClient(id, client: client, server: server)
        }
    }

    private func pumpFromServer(_ id: Int, client: NWConnection, server: NWConnection) {
        server.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] bytes, _, finished, error in
            guard let self else { return }
            if let bytes, !bytes.isEmpty {
                self.state.withLock { state in
                    if state.holdsReplies {
                        state.heldReplies.append((id, bytes))
                    } else {
                        client.send(content: bytes, completion: .contentProcessed { _ in })
                    }
                }
            }
            if finished || error != nil {
                if self.state.withLock({ $0.pairs.removeValue(forKey: id) != nil }) {
                    client.cancel()
                    server.cancel()
                }
                return
            }
            self.pumpFromServer(id, client: client, server: server)
        }
    }

    /// Counts the SMB2 requests in the client's bytes. A frame is a 4-byte length and then one
    /// message or a chain of them, each naming the offset of the next.
    private func count(_ bytes: Data, from id: Int) {
        state.withLock { state in
            var buffer = state.unparsed[id, default: Data()] + bytes
            while buffer.count >= 4 {
                let length = Int(buffer[buffer.startIndex + 1]) << 16
                    | Int(buffer[buffer.startIndex + 2]) << 8
                    | Int(buffer[buffer.startIndex + 3])
                guard buffer.count >= 4 + length else { break }
                let frame = Data(buffer.dropFirst(4).prefix(length))
                buffer = Data(buffer.dropFirst(4 + length))
                var offset = 0
                while offset + 24 <= frame.count {
                    guard frame[offset] == 0xFE else {
                        state.traffic.requests[.sealed, default: 0] += 1
                        break
                    }
                    let code = UInt16(frame[offset + 12]) | UInt16(frame[offset + 13]) << 8
                    if let command = SMBCommand(rawValue: code) {
                        state.traffic.requests[command, default: 0] += 1
                    }
                    let next = Int(frame[offset + 20]) | Int(frame[offset + 21]) << 8
                        | Int(frame[offset + 22]) << 16 | Int(frame[offset + 23]) << 24
                    guard next > 0 else { break }
                    offset += next
                }
            }
            state.unparsed[id] = buffer
        }
    }
}
