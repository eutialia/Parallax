import Foundation
import Testing
import ParallaxCore
import ParallaxCoreTestSupport

@Suite("ServerLinkQuality — properties")
struct ServerLinkQualityProperties {
    @Test("ignores non-positive and non-finite inputs while keeping valid fields")
    func sanitizesInvalidInputs() {
        let invalid = LinkSample(rttSeconds: -0.5, throughputBitsPerSecond: .nan)
        #expect(invalid.isEmpty)
        #expect(LinkSample(rttSeconds: 0, throughputBitsPerSecond: .infinity).isEmpty)

        let partial = LinkSample(rttSeconds: 0.004, throughputBitsPerSecond: 0)
        #expect(!partial.isEmpty)
        #expect(partial.rttSeconds == 0.004)
        #expect(partial.throughputBitsPerSecond == nil)
    }

    @Test("LinkSample.from excludes TLS handshake time, handles QUIC and reused sockets, and enforces the 32 KiB / 1 ms throughput floor")
    func extractsTransportMetricsCleanly() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

        // TLS over TCP: connectStart..secureStart (6 ms) is pure TCP RTT; TLS took another 18 ms.
        let tls = LinkSample.from(
            connectStart: t0,
            connectEnd: t0.addingTimeInterval(0.024),
            secureStart: t0.addingTimeInterval(0.006),
            responseStart: t0.addingTimeInterval(0.030),
            responseEnd: t0.addingTimeInterval(0.038),
            bodyBytes: 65_536
        )
        #expect(abs((tls?.rttSeconds ?? 0) - 0.006) < 1e-9)
        #expect(abs((tls?.throughputBitsPerSecond ?? 0) - (65_536.0 * 8.0 / 0.008)) < 1.0)

        // QUIC: secureStart == connectStart falls through to connectEnd.
        let quic = LinkSample.from(
            connectStart: t0,
            connectEnd: t0.addingTimeInterval(0.012),
            secureStart: t0,
            responseStart: nil,
            responseEnd: nil,
            bodyBytes: 0
        )
        #expect(abs((quic?.rttSeconds ?? 0) - 0.012) < 1e-9)
        #expect(quic?.throughputBitsPerSecond == nil)

        // Reused socket with body below the 32 KiB floor produces nil (no burst noise).
        let tiny = LinkSample.from(
            connectStart: nil,
            connectEnd: nil,
            secureStart: nil,
            responseStart: t0,
            responseEnd: t0.addingTimeInterval(0.005),
            bodyBytes: LinkSample.minimumThroughputBytes - 1
        )
        #expect(tiny == nil)

        // Transfer faster than 1 ms floor is rejected as burst/clock-resolution noise.
        let burst = LinkSample.from(
            connectStart: nil,
            connectEnd: nil,
            secureStart: nil,
            responseStart: t0,
            responseEnd: t0.addingTimeInterval(0.0005),
            bodyBytes: 131_072
        )
        #expect(burst == nil)
    }

    @Test("EWMA blends samples (α = 0.35), stays bounded, isolates servers, respects Low Data Mode, and resets cleanly")
    func ewmaBlendingBoundsIsolationAndReset() {
        let store = ServerLinkQuality()
        let a = "server-a"
        let b = "server-b"

        #expect(store.snapshot(for: a) == nil)

        // Exact EWMA blend check: 0.010 * 0.65 + 0.110 * 0.35 = 0.045 (not 0.110).
        store.record(LinkSample(rttSeconds: 0.010, throughputBitsPerSecond: 100_000_000), for: a)
        store.record(LinkSample(rttSeconds: 0.110, throughputBitsPerSecond: 200_000_000), for: a)
        let blended = store.snapshot(for: a)
        #expect(abs((blended?.rttSeconds ?? 0) - 0.045) < 1e-12)
        #expect(abs((blended?.throughputBitsPerSecond ?? 0) - 135_000_000) < 1e-6)

        var generator = SeededGenerator(seed: 0x114C_0A11)
        var minRTT = 0.010
        var maxRTT = 0.110
        var minBPS = 100_000_000.0
        var maxBPS = 200_000_000.0

        for _ in 0..<50 {
            let rtt = Double.random(in: 0.001...0.250, using: &generator)
            let bps = Double.random(in: 5_000_000...800_000_000, using: &generator)
            minRTT = min(minRTT, rtt)
            maxRTT = max(maxRTT, rtt)
            minBPS = min(minBPS, bps)
            maxBPS = max(maxBPS, bps)
            store.record(LinkSample(rttSeconds: rtt, throughputBitsPerSecond: bps), for: a)

            let snap = store.snapshot(for: a)
            #expect(snap != nil)
            if let snap, let r = snap.rttSeconds, let t = snap.throughputBitsPerSecond {
                #expect(r >= minRTT - 1e-12 && r <= maxRTT + 1e-12)
                #expect(t >= minBPS - 1e-6 && t <= maxBPS + 1e-6)
            }
        }

        // Server B remains unaffected by Server A's samples.
        #expect(store.snapshot(for: b) == nil)

        // Low Data Mode suppresses snapshots even while samples exist, and survives resetSamples().
        store.setConstrained(true)
        #expect(store.snapshot(for: a) == nil)
        store.resetSamples()
        store.record(LinkSample(rttSeconds: 0.002, throughputBitsPerSecond: 500_000_000), for: a)
        #expect(store.snapshot(for: a) == nil)

        // Lifting Low Data Mode exposes the fresh sample; resetting drops it.
        store.setConstrained(false)
        #expect(store.snapshot(for: a)?.rttSeconds == 0.002)
        store.resetSamples()
        #expect(store.snapshot(for: a) == nil)
    }

    @Test("partial samples preserve the previously measured complementary field")
    func partialSamplePreservesExistingField() {
        let store = ServerLinkQuality()
        let id = "srv"
        store.record(LinkSample(rttSeconds: 0.005, throughputBitsPerSecond: nil), for: id)
        store.record(LinkSample(rttSeconds: nil, throughputBitsPerSecond: 200_000_000), for: id)

        let snap = store.snapshot(for: id)
        #expect(snap?.rttSeconds == 0.005)
        #expect(snap?.throughputBitsPerSecond == 200_000_000)
    }
}
