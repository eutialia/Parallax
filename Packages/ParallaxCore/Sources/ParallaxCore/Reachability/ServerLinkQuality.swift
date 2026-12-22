import Foundation
import Synchronization

/// One live transport observation for a server, captured with zero extra network probes from
/// normal API traffic (`URLSessionTaskMetrics`), image downloads, or file-server probe reads.
public struct LinkSample: Sendable, Equatable {
    /// Network round-trip time in seconds (TCP connect RTT or file-server metadata RTT),
    /// independent of server CPU/database time. `nil` when not observed on this exchange.
    public let rttSeconds: Double?
    /// Observed payload transfer rate in bits per second (`bytes * 8 / transferSeconds`),
    /// `nil` when the transfer was too small or below clock resolution.
    public let throughputBitsPerSecond: Double?

    public init(rttSeconds: Double? = nil, throughputBitsPerSecond: Double? = nil) {
        self.rttSeconds = rttSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.throughputBitsPerSecond = throughputBitsPerSecond.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    public var isEmpty: Bool { rttSeconds == nil && throughputBitsPerSecond == nil }

    /// Minimum payload size (32 KiB) and transfer duration (1 ms) required to compute a meaningful
    /// sustained wire-throughput sample (filtering out single-packet JSON bursts).
    public static let minimumThroughputBytes: Int64 = 32_768
    public static let minimumThroughputSeconds: Double = 0.001

    /// Computes wire throughput in bits per second when `bytes` and `durationSeconds` meet the
    /// noise floors, or `nil` otherwise. Shared by HTTP metrics and file-server probe readers.
    public static func throughput(bytes: Int64, durationSeconds: Double) -> Double? {
        guard bytes >= minimumThroughputBytes,
              durationSeconds.isFinite,
              durationSeconds >= minimumThroughputSeconds
        else { return nil }
        let bps = Double(bytes) * 8.0 / durationSeconds
        return bps.isFinite && bps > 0 ? bps : nil
    }

    /// Pure metric extractor for connect RTT and payload throughput, shared by `from(metrics:)`
    /// and property tests.
    public static func from(
        connectStart: Date?,
        connectEnd: Date?,
        secureStart: Date?,
        responseStart: Date?,
        responseEnd: Date?,
        bodyBytes: Int64
    ) -> LinkSample? {
        let rtt: Double?
        if let connectStart, let connectEnd {
            // For TLS over TCP, stop at `secureStart` to exclude TLS handshake CPU/extra RTT.
            // For plain HTTP (`secureStart == nil`) or QUIC (`secureStart == connectStart`),
            // fall back to `connectEnd`.
            let end = if let secureStart, secureStart > connectStart {
                secureStart
            } else {
                connectEnd
            }
            let dt = end.timeIntervalSince(connectStart)
            rtt = dt.isFinite && dt > 0 ? dt : nil
        } else {
            rtt = nil
        }

        let bps: Double?
        if let responseStart, let responseEnd {
            bps = throughput(bytes: bodyBytes, durationSeconds: responseEnd.timeIntervalSince(responseStart))
        } else {
            bps = nil
        }

        let sample = LinkSample(rttSeconds: rtt, throughputBitsPerSecond: bps)
        return sample.isEmpty ? nil : sample
    }

    /// Extracts pure TCP/QUIC connect RTT and wire-transfer throughput from `URLSessionTaskMetrics`.
    /// Ignores local cache hits and sub-threshold payloads.
    public static func from(metrics: URLSessionTaskMetrics?) -> LinkSample? {
        guard let tx = metrics?.transactionMetrics.last(where: { $0.resourceFetchType == .networkLoad })
        else { return nil }
        return from(
            connectStart: tx.connectStartDate,
            connectEnd: tx.connectEndDate,
            secureStart: tx.secureConnectionStartDate,
            responseStart: tx.responseStartDate,
            responseEnd: tx.responseEndDate,
            bodyBytes: tx.countOfResponseBodyBytesReceived
        )
    }
}

/// Live smoothed transport quality for a server on the device's current network path.
/// Both fields, when present, are guaranteed positive and finite.
public struct LinkQuality: Sendable, Equatable {
    /// Smoothed network RTT in seconds, or `nil` if no fresh connect/probe RTT has been seen.
    public let rttSeconds: Double?
    /// Smoothed wire throughput in bits per second, or `nil` if no meaningful transfer has been seen.
    public let throughputBitsPerSecond: Double?

    public init(rttSeconds: Double?, throughputBitsPerSecond: Double?) {
        self.rttSeconds = rttSeconds
        self.throughputBitsPerSecond = throughputBitsPerSecond
    }
}

/// Process-wide, ephemeral store of live per-server transport telemetry. Lock-protected (`Mutex`)
/// so reads on the playback-open path require zero actor hops and writes from any `URLSession`
/// or file-reader task never contend with the main actor.
///
/// Cleared whenever `ConnectivityMonitor` observes a network path transition (offline↔online,
/// Low Data Mode change, or active interface switch). When Low Data Mode (`isConstrained`) is
/// active, `snapshot(for:)` returns `nil` so callers stay on the conservative default buffer.
public final class ServerLinkQuality: Sendable {
    private static let ewmaAlpha = 0.35

    private struct Entry {
        var rttSeconds: Double?
        var throughputBitsPerSecond: Double?
    }

    private struct State {
        var entries: [String: Entry] = [:]
        var isConstrained = false
    }

    private let state = Mutex(State())

    public init() {}

    /// Blends `sample` into `serverID`'s live estimate using EWMA (`α = 0.35`).
    public func record(_ sample: LinkSample, for serverID: String) {
        guard !sample.isEmpty else { return }
        state.withLock { state in
            var entry = state.entries[serverID] ?? Entry()
            if let rtt = sample.rttSeconds {
                entry.rttSeconds = entry.rttSeconds
                    .map { $0 * (1 - Self.ewmaAlpha) + rtt * Self.ewmaAlpha } ?? rtt
            }
            if let bps = sample.throughputBitsPerSecond {
                entry.throughputBitsPerSecond = entry.throughputBitsPerSecond
                    .map { $0 * (1 - Self.ewmaAlpha) + bps * Self.ewmaAlpha } ?? bps
            }
            state.entries[serverID] = entry
        }
    }

    /// Current link snapshot for `serverID`, or `nil` when unmeasured or when Low Data Mode
    /// (`isConstrained`) is active.
    public func snapshot(for serverID: String) -> LinkQuality? {
        state.withLock { state in
            guard !state.isConstrained, let entry = state.entries[serverID] else { return nil }
            return LinkQuality(
                rttSeconds: entry.rttSeconds,
                throughputBitsPerSecond: entry.throughputBitsPerSecond
            )
        }
    }

    /// Drops all cached per-server estimates (called on network path or interface transitions).
    public func resetSamples() {
        state.withLock { $0.entries.removeAll() }
    }

    /// Updates the OS Low Data Mode flag.
    public func setConstrained(_ constrained: Bool) {
        state.withLock { $0.isConstrained = constrained }
    }
}
