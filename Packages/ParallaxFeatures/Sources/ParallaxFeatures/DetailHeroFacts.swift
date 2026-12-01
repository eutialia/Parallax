import ParallaxCore

/// A filled badge in a detail hero, and what VoiceOver calls it.
public nonisolated struct DetailBadge: Hashable, Sendable {
    public let label: String
    public let accessibilityLabel: String
}

extension DetailMetadata {
    /// The hero's fact line, its parts joined by middle dots. Nil when there are none.
    public var line: String? {
        textParts.isEmpty ? nil : textParts.joined(separator: " · ")
    }

    /// The quality badges, then CC when the item has subtitles.
    public var badges: [DetailBadge] {
        qualityLabels.map { DetailBadge(label: $0, accessibilityLabel: $0) }
            + (hasSubtitles ? [DetailBadge(label: "CC", accessibilityLabel: "Subtitles available")] : [])
    }
}
