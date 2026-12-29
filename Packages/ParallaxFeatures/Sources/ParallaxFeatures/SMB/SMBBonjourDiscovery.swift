import Foundation
import Observation
import ParallaxCore

/// The SMB servers Bonjour sees (`_smb._tcp`), for the add-server form to list.
@Observable
@MainActor
public final class SMBBonjourDiscovery {
    public private(set) var discovered: [SMBDiscoveredServer] = []

    /// Starts one live browse: a stream of the COMPLETE set of services currently on the
    /// network, re-sent on every change, that stops browsing when its consumer goes away.
    private let browse: @MainActor () -> AsyncStream<[SMBService]>
    private var browsing: Task<Void, Never>?

    public init(browse: @escaping @MainActor () -> AsyncStream<[SMBService]>) {
        self.browse = browse
    }

    public func start() {
        guard browsing == nil else { return }
        // Fresh scan each time the picker opens; `ingest` then reconciles against each
        // snapshot, so a host that later leaves the network drops out on its own.
        discovered = []
        Log.network.info("SMB Bonjour discovery starting")
        browseAgain()
    }

    /// Replaces the browse with a fresh one, keeping the rows until its first snapshot
    /// reconciles them: on a return to the app, the browse running before it left may have
    /// failed while it was away, or be failing now.
    public func restart() {
        browsing?.cancel()
        Log.network.info("SMB Bonjour discovery restarting")
        browseAgain()
    }

    private func browseAgain() {
        let services = browse()
        browsing = Task { [weak self] in
            for await snapshot in services {
                self?.ingest(snapshot)
            }
            // The browser failed, so a later `start()` opens a fresh one. Only `stop()` and
            // `restart()` cancel a browse, and each has already emptied or refilled the slot, which a newer
            // browse may hold by now.
            if !Task.isCancelled { self?.browsing = nil }
        }
    }

    public func stop() {
        browsing?.cancel()
        browsing = nil
        Log.network.info("SMB Bonjour discovery stopped")
    }

    // MARK: - Result ingestion

    private func ingest(_ services: [SMBService]) {
        // Each snapshot is the COMPLETE current set, so reconcile `discovered` against it rather
        // than appending — a host that left the network (its service dropped from the set) must
        // stop being offered as a connectable row, not linger until the picker is reopened.
        // Sorted by name for stable row order.
        // A fresh browse looks every hostname up again, so a server already listed keeps its row
        // until its answer is in.
        let servers = services.sorted { $0.name < $1.name }.compactMap { service in
            service.target.map { SMBDiscoveredServer(name: service.name, host: Self.address(of: $0)) }
                ?? discovered.first { $0.name == service.name }
        }
        guard servers != discovered else { return }
        discovered = servers
        Log.network.info("SMB Bonjour: \(servers.count) host(s) currently on the network")
    }

    private static func address(of target: SMBService.Target) -> String {
        let host = target.host.hasSuffix(".") ? String(target.host.dropLast()) : target.host
        return target.port == 445 ? host : "\(host):\(target.port)"
    }

    /// The live browse, for `browse`.
    public static func liveServices() -> AsyncStream<[SMBService]> {
        SMBServiceBrowser.services()
    }
}
