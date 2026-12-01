import Foundation
import JellyfinAPI
import ParallaxCore

extension MediaSegmentDto {
    /// Maps the SDK DTO to the domain model, or nil when the positional data is
    /// unusable: missing start/end, or a span that is empty once its bounds are in
    /// microseconds, which a half-open `contains` could never match and `skip` would seek
    /// to ~0. Ticks are 100-ns units — `/10` converts to microseconds, matching
    /// `BaseItemDto.toEpisode`'s runtime mapping.
    func toMediaSegment() -> MediaSegment? {
        guard let id, let startTicks, let endTicks else { return nil }
        let (start, end) = (startTicks / 10, endTicks / 10)
        guard end > start else { return nil }
        return MediaSegment(id: id, kind: Self.kind(from: type), start: .microseconds(start), end: .microseconds(end))
    }

    private static func kind(from type: MediaSegmentType?) -> MediaSegmentKind {
        switch type {
        case .intro: .intro
        case .outro: .outro
        case .recap: .recap
        case .preview: .preview
        case .commercial: .commercial
        case .unknown, nil: .unknown
        }
    }
}
