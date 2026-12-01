import Foundation
import ParallaxPlayback

/// Named AVKit buffering profiles for on-device startup-time A/B testing (Plan C).
/// `.fastStart` is the SHIPPING default, promoted from the 2026-07-08 device A/B
/// (Jellyfin over VPN: System 3152ms → Fast Start 1991ms; control rows confirmed
/// the gap exceeds network jitter). `.system` stays pickable as the control.
/// A third candidate, "Fast Start (Eager)" (`automaticallyWaitsToMinimizeStalling =
/// false`), was DELETED in the same pass: it wedged the loading scrim forever (first
/// frame rendered, first `.playing` beat never landed) and measured no faster —
/// see the note in `StartupTuning`.
public enum StartupProfile: String, CaseIterable, Sendable {
    case system
    case fastStart

    public var tuning: StartupTuning {
        switch self {
        case .system:
            .systemDefault
        case .fastStart:
            StartupTuning(preferredForwardBufferSeconds: 3)
        }
    }

    public var displayName: String {
        switch self {
        case .system: "System"
        case .fastStart: "Fast Start"
        }
    }
}

extension StartupProfile {
    /// The profile a stored value names, or `.fastStart`, the shipping default, when nothing was
    /// ever picked or the value names no profile any more (a device that had the deleted Eager
    /// selected).
    nonisolated static func stored(_ value: String?) -> StartupProfile {
        value.flatMap(StartupProfile.init(rawValue:)) ?? .fastStart
    }
}

/// Synchronous `UserDefaults`-backed persistence for the selected `StartupProfile`
/// (`debug.startupTuning.v1`). Synchronous by design: the engine factory in the app's
/// `AppEnvironment.live()` reads it inline from a non-async `@Sendable` closure, and
/// `UserDefaults` is already thread-safe.
///
/// The type + read path are release-clean (a chosen profile could ship later as a
/// real setting) — only the picker UI that writes it is `#if DEBUG`.
public struct StartupTuningStore: Sendable {
    private static let key = "debug.startupTuning.v1"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public var selected: StartupProfile {
        get { .stored(defaults.string(forKey: Self.key)) }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.key) }
    }
}
