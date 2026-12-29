/// An SMB server Bonjour found, as the add-server form lists it.
public nonisolated struct SMBDiscoveredServer: Sendable, Hashable, Identifiable {
    /// The Bonjour service name, unique on the network.
    public var id: String { name }
    public let name: String
    /// The address the form is filled with: a hostname, with its port when that is not 445. The
    /// name keeps working when the server's IP changes, and resolves only on the server's own
    /// network, so not over a VPN.
    public let host: String
}
