import Foundation
import Synchronization

/// The Samba server every SMB case signs in to, in a container started once per test process.
///
/// Its shares are folders of one temporary directory on this machine, so a case makes the files it
/// needs with `FileManager`. The image and its accounts are in `Fixtures/SambaServer`.
final class SambaServer: Sendable {
    struct Account: Sendable {
        let username: String
        let password: String
    }

    /// Signs in to `Media`, `Backup` and the hidden `Vault$`, and is refused by `Locked`.
    static let viewer = Account(username: "viewer", password: "viewer-pass")
    /// The account whose password a case changes. No other case may use it.
    static let rotating = Account(username: "rotating", password: "rotating-pass")

    struct Unavailable: Error, CustomStringConvertible {
        let description: String
    }

    /// The port Samba answers on, on the loopback address.
    let port: Int
    private let shares: URL
    private let container: String

    /// The one server of this test process.
    static var shared: SambaServer {
        get async throws { try await start.value }
    }

    private static let start = Task { try await SambaServer.launch() }

    private init(port: Int, shares: URL, container: String) {
        self.port = port
        self.shares = shares
        self.container = container
    }

    /// A new, empty folder in the `Media` share, named so no two cases meet in it.
    func makeMediaFolder(_ name: String = #function) throws -> (path: String, url: URL) {
        let folder = "\(name.prefix { $0 != "(" })-\(UUID().uuidString.prefix(8))"
        let url = shares.appending(path: "media/\(folder)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return (folder, url)
    }

    /// Changes an account's password on the server.
    func setPassword(_ password: String, for account: Account) async throws {
        try await Self.run("docker", "exec", container, "sh", "-c",
                           "printf '%s\\n%s\\n' '\(password)' '\(password)' | smbpasswd -s \(account.username)")
    }

    private static func launch() async throws -> SambaServer {
        let image = "parallax-smb-test"
        let context = Bundle.module.resourceURL!.appending(path: "Fixtures/SambaServer")
        do {
            try await run("docker", "build", "-q", "-t", image, context.path(percentEncoded: false))
        } catch {
            throw Unavailable(description: """
                The SMB cases need Docker to run their Samba server. Start OrbStack and run again. \
                (\(error))
                """)
        }
        let shares = FileManager.default.temporaryDirectory.appending(path: "parallax-smb-\(UUID().uuidString)")
        for share in ["media", "backup", "locked", "vault"] {
            try FileManager.default.createDirectory(at: shares.appending(path: share), withIntermediateDirectories: true)
        }
        let container = "parallax-smb-test-\(ProcessInfo.processInfo.processIdentifier)"
        let mounts = ["media", "backup", "locked", "vault"].flatMap {
            ["-v", "\(shares.appending(path: $0).path(percentEncoded: false)):/shares/\($0)"]
        }
        // The container ends itself after half an hour, so a test process that dies leaves none.
        try await run(["docker", "run", "-d", "--rm", "--name", container, "-p", "127.0.0.1:0:445"] + mounts
            + [image, "timeout", "1800", "smbd", "--foreground", "--no-process-group", "--debug-stdout"])
        leftovers.withLock { $0 = (container, shares) }
        atexit {
            guard let (name, shares) = SambaServer.leftovers.withLock({ $0 }) else { return }
            let remove = Process()
            remove.executableURL = URL(filePath: "/usr/bin/env")
            remove.arguments = ["docker", "rm", "-f", name]
            remove.standardOutput = FileHandle.nullDevice
            remove.standardError = FileHandle.nullDevice
            try? remove.run()
            remove.waitUntilExit()
            try? FileManager.default.removeItem(at: shares)
        }
        let mapping = try await run("docker", "port", container, "445/tcp")
        guard let port = mapping.split(separator: "\n").first?.split(separator: ":").last.flatMap({ Int($0) }) else {
            throw Unavailable(description: "docker reported no port for Samba: \(mapping)")
        }
        try await waitUntilListening(port: port, container: container)
        return SambaServer(port: port, shares: shares, container: container)
    }

    /// What this process made that outlives it.
    private static let leftovers = Mutex<(container: String, shares: URL)?>(nil)

    /// Samba is up once it answers a share listing. The port is mapped before smbd listens.
    private static func waitUntilListening(port: Int, container: String) async throws {
        for _ in 0..<100 {
            if (try? await run("docker", "exec", container, "smbclient", "-L", "127.0.0.1", "-U",
                               "\(viewer.username)%\(viewer.password)", "-g")) != nil { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Unavailable(description: "Samba in \(container) did not start listening")
    }

    @discardableResult
    private static func run(_ arguments: String...) async throws -> String {
        try await run(arguments)
    }

    @discardableResult
    private static func run(_ arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/env")
            process.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = "/usr/local/bin:/opt/homebrew/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
            process.environment = environment
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.terminationHandler = { finished in
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                if finished.terminationStatus == 0 {
                    continuation.resume(returning: text)
                } else {
                    let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    continuation.resume(throwing: Unavailable(
                        description: "\(arguments.prefix(3).joined(separator: " ")) failed: \(message)"))
                }
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }
}
