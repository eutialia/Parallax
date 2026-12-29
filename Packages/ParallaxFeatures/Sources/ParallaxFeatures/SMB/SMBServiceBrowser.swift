import dnssd
import Foundation
import Network
import ParallaxCore

private nonisolated let smbServiceType = "_smb._tcp"
private nonisolated let smbServiceDomain = "local."

/// Browses for SMB services and looks up where each one is reached. `NWBrowser` gives only names,
/// and Network.framework tells an address only to an open connection, so the lookup is DNS-SD's.
final class SMBServiceBrowser {
    private let browser = NWBrowser(for: .bonjour(type: smbServiceType, domain: smbServiceDomain), using: .tcp)
    private let continuation: AsyncStream<[SMBService]>.Continuation
    private var names: Set<String> = []
    private var targets: [String: SMBService.Target] = [:]
    private var lookups: [String: SMBServiceLookup] = [:]

    /// The complete current set on every change. A failed browser ends the stream, and ending the
    /// stream stops the browser.
    static func services() -> AsyncStream<[SMBService]> {
        let (stream, continuation) = AsyncStream<[SMBService]>.makeStream()
        let browser = SMBServiceBrowser(continuation: continuation)
        continuation.onTermination = { _ in Task { @MainActor in browser.stop() } }
        browser.start()
        return stream
    }

    private init(continuation: AsyncStream<[SMBService]>.Continuation) {
        self.continuation = continuation
    }

    private func start() {
        browser.stateUpdateHandler = { [continuation] state in
            switch state {
            case .ready:
                Log.network.info("SMB Bonjour browser ready")
            case .failed(let error):
                Log.network.error("SMB Bonjour browser failed: \(error)")
                continuation.finish()
            case .cancelled:
                Log.network.info("SMB Bonjour browser cancelled")
            default:
                break
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result in
                if case .service(let name, _, _, _) = result.endpoint { name } else { nil }
            }
            MainActor.assumeIsolated { self?.see(Set(names)) }
        }
        browser.start(queue: .main)
    }

    private func stop() {
        browser.cancel()
        for lookup in lookups.values { lookup.stop() }
        lookups = [:]
    }

    private func see(_ current: Set<String>) {
        for gone in names.subtracting(current) { lookups.removeValue(forKey: gone)?.stop() }
        for new in current.subtracting(names) {
            lookups[new] = SMBServiceLookup(name: new) { [weak self] in self?.found($0, for: new) }
        }
        names = current
        report()
    }

    private func found(_ target: SMBService.Target, for name: String) {
        lookups.removeValue(forKey: name)?.stop()
        targets[name] = target
        report()
    }

    private func report() {
        continuation.yield(names.map { SMBService(name: $0, target: targets[$0]) })
    }
}

/// Asks Bonjour for one service's hostname and port. DNS-SD holds this object unretained until
/// `stop()`, so its owner keeps it until then.
private final class SMBServiceLookup {
    private var query: DNSServiceRef?
    private let found: (SMBService.Target) -> Void

    init(name: String, found: @escaping (SMBService.Target) -> Void) {
        self.found = found
        let error = DNSServiceResolve(
            &query, 0, UInt32(kDNSServiceInterfaceIndexAny), name, smbServiceType, smbServiceDomain,
            { _, _, _, error, _, host, port, _, _, context in
                guard let context else { return }
                let lookup = Unmanaged<SMBServiceLookup>.fromOpaque(context).takeUnretainedValue()
                guard error == kDNSServiceErr_NoError, let host else {
                    Log.network.error("SMB Bonjour lookup failed: \(error)")
                    return
                }
                let target = SMBService.Target(host: String(cString: host), port: UInt16(bigEndian: port))
                MainActor.assumeIsolated { lookup.found(target) }
            },
            Unmanaged.passUnretained(self).toOpaque())
        guard error == kDNSServiceErr_NoError else {
            Log.network.error("SMB Bonjour lookup failed to start: \(error)")
            return
        }
        DNSServiceSetDispatchQueue(query, .main)
    }

    func stop() {
        guard let query else { return }
        DNSServiceRefDeallocate(query)
        self.query = nil
    }
}
