import ParallaxCore

/// The top-corner mark a tile wears: a ring while a title is mid-watch, the check once it is done.
/// The ring fills up into the check.
public nonisolated enum WatchedBadge: Equatable, Sendable {
    case none
    /// The watched fraction, 0 to 1.
    case inProgress(Double)
    case watched

    /// The check when played, the ring while mid-watch. A series has no single position, so it
    /// is the check or nothing.
    public init(_ item: Item) {
        if item.userData.played {
            self = .watched
        } else if let fraction = item.playbackProgress, fraction > 0, fraction < 1 {
            self = .inProgress(fraction)
        } else {
            self = .none
        }
    }

    /// How far the ring is drawn. Floored, so a title just started still reads as a ring.
    public var ring: Double? {
        guard case .inProgress(let fraction) = self else { return nil }
        return min(max(fraction, 0.05), 1)
    }

    /// What VoiceOver says of a tile wearing this badge and `footer` on its art: the badge's
    /// value, or with no badge, the bar's.
    public func accessibilityValue(beside footer: TileText.Footer?) -> String {
        switch (self, footer?.progress) {
        case (.none, let progress?): WatchedBadge.inProgress(progress).accessibilityValue
        default: accessibilityValue
        }
    }

    /// A title started reads at least 1%, and one not finished at most 99%: rounding would say
    /// 0% under a drawn ring, or 100% without the check.
    public var accessibilityValue: String {
        switch self {
        case .none: ""
        case .inProgress(let fraction): "\(min(max(Int((fraction * 100).rounded()), 1), 99))% watched"
        case .watched: "Watched"
        }
    }
}
