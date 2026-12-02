import Foundation

/// Optional AVKit startup/buffering knobs for on-device time-to-first-frame tuning.
/// Every field is `nil` by default (`.systemDefault`) — a `nil` field means the
/// corresponding `AVPlayerItem`/`AVPlayer` property is left completely untouched by
/// `AVKitEngine`, not merely set to its documented default. That distinction matters:
/// touching a property at all can pin behavior against a future OS default change,
/// so `.systemDefault` must apply nothing.
public struct StartupTuning: Sendable, Equatable {
    /// Seconds of forward buffer AVFoundation should target until the item plays.
    /// `nil` = leave `AVPlayerItem.preferredForwardBufferDuration` untouched (system
    /// heuristic).
    public let preferredForwardBufferSeconds: Double?

    // NOTE: an `automaticallyWaitsToMinimizeStalling` knob (the "Fast Start (Eager)"
    // profile) was DELETED after on-device A/B (2026-07-08): under `waits == false` the
    // first `.playing` beat never landed (loading scrim wedged forever over a rendered
    // first frame) and it measured no faster than plain Fast Start. Don't resurrect it
    // without fixing first-beat emission; the `playbackStalledNotification` stall
    // fallback it required (final-review I1) was deleted with it — that notification
    // only posts when `waits == false`.

    public static let systemDefault = StartupTuning(
        preferredForwardBufferSeconds: nil
    )

    /// What the app ships. A 3 s target holds only until the item plays, so it costs no
    /// buffer afterwards. Measured on a device on 2026-07-08, Jellyfin over a VPN: 1991 ms
    /// to the first frame, against 3152 ms untouched.
    public static let fastStart = StartupTuning(preferredForwardBufferSeconds: 3)

    public init(preferredForwardBufferSeconds: Double?) {
        self.preferredForwardBufferSeconds = preferredForwardBufferSeconds
    }
}
