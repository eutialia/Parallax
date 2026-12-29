/// An SMB server as Bonjour advertises it (`_smb._tcp`).
public nonisolated struct SMBService: Sendable, Hashable {
    /// Where the server is reached.
    public struct Target: Sendable, Hashable {
        /// A full DNS name, with the dot that ends one: `Anas-MacBook-Pro.local.`
        public let host: String
        public let port: UInt16

        public init(host: String, port: UInt16) {
            self.host = host
            self.port = port
        }
    }

    /// What its owner called the server. It is not a hostname: "Ana's MacBook Pro".
    public let name: String
    /// Nil until Bonjour has looked it up.
    public let target: Target?

    public init(name: String, target: Target?) {
        self.name = name
        self.target = target
    }
}
