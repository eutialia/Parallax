import Foundation
import Network

/// `ReachabilityMonitoring` backed by `NWPathMonitor`, one per read: iPadOS runs the app's flows
/// once per window, and a stream shared by two ends for both when one window closes.
public struct NWPathReachabilityMonitor: ReachabilityMonitoring {
    public init() {}

    public var pathUpdates: AsyncStream<ReachabilityState> {
        let (stream, continuation) = AsyncStream<ReachabilityState>.makeStream()
        let watching = Task {
            var last: (state: ReachabilityState, primary: NWInterface.InterfaceType?, isExpensive: Bool)?
            for await path in NWPathMonitor() {
                let primary = path.availableInterfaces.first?.type
                let switched = last.map { $0.primary != primary || $0.isExpensive != path.isExpensive } ?? false
                let state = ReachabilityState(
                    isSatisfied: path.status == .satisfied,
                    isConstrained: path.isConstrained,
                    interfaceGeneration: (last?.state.interfaceGeneration ?? 0) + (switched ? 1 : 0)
                )
                if state != last?.state { continuation.yield(state) }
                last = (state, primary, path.isExpensive)
            }
        }
        continuation.onTermination = { _ in watching.cancel() }
        return stream
    }
}
