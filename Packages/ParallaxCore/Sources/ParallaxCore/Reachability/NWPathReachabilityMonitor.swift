import Foundation
import Network

/// `ReachabilityMonitoring` backed by `NWPathMonitor`. The `Network` framework is available on
/// both iOS and tvOS with no API divergence, so this lives in the package with **no `#if os`** —
/// the same SwiftUI-free reachability primitive serves every platform (honors the zero-drift rule).
///
/// Dedupes to state transitions and emits the initial state exactly once, so a downstream
/// `onChange` only sees real offline↔online or constrained↔unconstrained edges.
///
/// `@unchecked Sendable`: the only mutable state (`lastState`) is read/written solely inside
/// the `pathUpdateHandler`, which `NWPathMonitor` invokes serially on `monitorQueue` — so there's
/// no concurrent access to protect with a lock.
public final class NWPathReachabilityMonitor: ReachabilityMonitoring, @unchecked Sendable {
    public let pathUpdates: AsyncStream<ReachabilityState>

    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.lhdev.parallax.reachability")
    private let continuation: AsyncStream<ReachabilityState>.Continuation
    /// Last forwarded state and primary active interface signature, mutated only on `monitorQueue`.
    private var lastState: ReachabilityState?
    private var lastPrimaryInterface: NWInterface.InterfaceType?
    private var lastExpensive: Bool?
    private var interfaceGeneration = 0

    public init() {
        let (stream, continuation) = AsyncStream<ReachabilityState>.makeStream()
        self.pathUpdates = stream
        self.continuation = continuation

        monitor.pathUpdateHandler = { [weak self, continuation] path in
            guard let self else {
                continuation.yield(ReachabilityState(
                    isSatisfied: path.status == .satisfied,
                    isConstrained: path.isConstrained
                ))
                return
            }
            let primaryInterface = path.availableInterfaces.first?.type
            let expensive = path.isExpensive
            let interfaceChanged = self.lastExpensive != nil
                && (self.lastPrimaryInterface != primaryInterface || self.lastExpensive != expensive)
            if interfaceChanged {
                self.interfaceGeneration &+= 1
            }
            self.lastPrimaryInterface = primaryInterface
            self.lastExpensive = expensive

            let state = ReachabilityState(
                isSatisfied: path.status == .satisfied,
                isConstrained: path.isConstrained,
                interfaceGeneration: self.interfaceGeneration
            )
            if self.lastState != state {
                self.lastState = state
                continuation.yield(state)
            }
        }
        monitor.start(queue: monitorQueue)
    }

    deinit {
        monitor.cancel()
        continuation.finish()
    }
}
