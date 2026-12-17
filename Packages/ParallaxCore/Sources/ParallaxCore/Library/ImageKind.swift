import Foundation

public enum ImageKind: Sendable, Hashable, Codable {
    case primary
    case backdrop(index: Int)
    case logo
    case thumb
    case banner
    case art
    case disc
    /// The server's picture of a chapter, by the chapter's index.
    case chapter(index: Int)

    // Wire-format segment used in /Items/{id}/Images/{segment}[/{index}]
    // public: ImageURLBuilder in ParallaxJellyfin reads this cross-module.
    public var pathSegment: String {
        switch self {
        case .primary: return "Primary"
        case .backdrop: return "Backdrop"
        case .logo: return "Logo"
        case .thumb: return "Thumb"
        case .banner: return "Banner"
        case .art: return "Art"
        case .disc: return "Disc"
        case .chapter: return "Chapter"
        }
    }
}
