import Foundation
import ParallaxCore

/// Maps live per-server link quality and stream bitrate to an initial `AVPlayerItem` forward
/// buffer target (in seconds), replacing static IP/hostname heuristics.
///
/// The cap holds ONLY until the first `.playing` beat (`AVKitEngine.releaseStartupTuning`),
/// after which AVFoundation manages steady-state buffering unconstrained (`0`). Returning `nil`
/// leaves the engine's `StartupTuning` (`3.0 s`) in place.
nonisolated enum StartupBufferPolicy {
    /// Conservative reference bitrate (50 Mbps, representative of a high-bitrate 4K stream) used
    /// when a stream does not report its video bitrate (e.g. a direct-play MP4 without bitrate
    /// metadata). Requires >= 300 Mbps wire throughput to unlock Tier 0 (0.5 s).
    static let fallbackBitrateBitsPerSecond: Double = 50_000_000

    /// Dynamic startup forward-buffer scale (seconds), or `nil` to keep the engine default (3.0 s).
    ///
    /// Scale table (direct play / SMB  |  transcode):
    /// - Tier 0 (Ultra-fast: RTT ≤ 8 ms,  headroom ≥ 6.0×):  **0.5 s**  | **1.5 s**
    /// - Tier 1 (Fast:       RTT ≤ 20 ms, headroom ≥ 3.5×):  **0.75 s** | **2.0 s**
    /// - Tier 2 (Good:       RTT ≤ 45 ms, headroom ≥ 2.5×):  **1.25 s** | **2.5 s**
    /// - Tier 3 (Moderate:   RTT ≤ 90 ms, headroom ≥ 1.5×):  **2.0 s**  | **3.0 s (`nil`)**
    /// - Tier 4 (Slow / constrained / unmeasured):           **3.0 s (`nil`)** | **3.0 s (`nil`)**
    ///
    /// When either RTT or throughput is absent, that axis caps at Tier 1 (0.75 s / 2.0 s) so
    /// sub-0.75s buffering only unlocks when both low RTT and high headroom are confirmed.
    static func targetSeconds(
        link: LinkQuality?,
        streamBitrateBitsPerSecond: Double?,
        isTranscode: Bool
    ) -> Double? {
        guard let link, link.rttSeconds != nil || link.throughputBitsPerSecond != nil else {
            return nil
        }

        let rttTier: Int
        if let rtt = link.rttSeconds {
            switch rtt {
            case ...0.008: rttTier = 0
            case ...0.020: rttTier = 1
            case ...0.045: rttTier = 2
            case ...0.090: rttTier = 3
            default:       rttTier = 4
            }
        } else {
            // Throughput-only (e.g. reused sockets after reset): cap at Tier 1 until an RTT lands.
            rttTier = 1
        }

        let throughputTier: Int
        if let bps = link.throughputBitsPerSecond {
            let bitrate = streamBitrateBitsPerSecond.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                ?? fallbackBitrateBitsPerSecond
            let headroom = bps / bitrate
            switch headroom {
            case 6.0...: throughputTier = 0
            case 3.5...: throughputTier = 1
            case 2.5...: throughputTier = 2
            case 1.5...: throughputTier = 3
            default:     throughputTier = 4
            }
        } else {
            // RTT-only (before a >= 32 KiB transfer completes): cap at Tier 1 until throughput lands.
            throughputTier = 1
        }

        let tier = max(rttTier, throughputTier)
        if isTranscode {
            switch tier {
            case 0: return 1.5
            case 1: return 2.0
            case 2: return 2.5
            default: return nil
            }
        } else {
            switch tier {
            case 0: return 0.5
            case 1: return 0.75
            case 2: return 1.25
            case 3: return 2.0
            default: return nil
            }
        }
    }
}
