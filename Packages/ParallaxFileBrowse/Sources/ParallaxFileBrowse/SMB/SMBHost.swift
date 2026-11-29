import Foundation

/// A server as the user typed it: a name or an address, with or without a port.
enum SMBHost {
    /// The numeric addresses `host` stands for, each in the `address:port` form libsmb2 connects
    /// to, in the order the system prefers them.
    ///
    /// A name is looked up on a thread of its own, because the lookup blocks and cannot be
    /// stopped. When `deadline` passes first the caller gets `timedOut` and the lookup's answer
    /// is dropped when it comes.
    static func addresses(of host: String, before deadline: SMBDeadline) async throws -> [String] {
        let (name, port) = split(host)
        guard !name.isEmpty else { throw FileShareError.connectionLost }
        if let numeric = lookUp(name, port: port, flags: AI_NUMERICHOST) { return numeric }

        let reply = SMBReply<[String]>()
        Thread.detachNewThread {
            reply.settle(lookUp(name, port: port, flags: 0).map { .success($0) } ?? .failure(FileShareError.connectionLost))
        }
        let timer = Task {
            guard (try? await deadline.wait()) != nil else { return }
            reply.settle(.failure(FileShareError.timedOut))
        }
        defer { timer.cancel() }
        return try await reply.value()
    }

    /// The name and the port of a typed server: `nas.local`, `nas.local:4450`, `fe80::1` or
    /// `[fe80::1]:4450`. The port is 445 when none is given.
    static func split(_ host: String) -> (name: String, port: String) {
        if host.hasPrefix("["), let close = host.firstIndex(of: "]") {
            let name = String(host[host.index(after: host.startIndex)..<close])
            let rest = host[host.index(after: close)...]
            return (name, rest.hasPrefix(":") ? String(rest.dropFirst()) : "445")
        }
        let parts = host.split(separator: ":", omittingEmptySubsequences: false)
        // More than one colon is a bare IPv6 address.
        guard parts.count == 2 else { return (host, "445") }
        return (String(parts[0]), String(parts[1]))
    }

    /// nil when `name` has no address.
    private static func lookUp(_ name: String, port: String, flags: Int32) -> [String]? {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = flags
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, port, &hints, &found) == 0, let found else { return nil }
        defer { freeaddrinfo(found) }
        var addresses: [String] = []
        for entry in sequence(first: found, next: { $0.pointee.ai_next }) {
            var text = [UInt8](repeating: 0, count: Int(NI_MAXHOST))
            let named = text.withUnsafeMutableBytes { buffer in
                getnameinfo(
                    entry.pointee.ai_addr, entry.pointee.ai_addrlen,
                    buffer.baseAddress?.assumingMemoryBound(to: CChar.self), socklen_t(buffer.count), nil, 0, NI_NUMERICHOST)
            }
            guard named == 0 else { continue }
            let address = String(decoding: text.prefix { $0 != 0 }, as: UTF8.self)
            let formatted = entry.pointee.ai_family == AF_INET6 ? "[\(address)]:\(port)" : "\(address):\(port)"
            if !addresses.contains(formatted) { addresses.append(formatted) }
        }
        return addresses.isEmpty ? nil : addresses
    }
}
