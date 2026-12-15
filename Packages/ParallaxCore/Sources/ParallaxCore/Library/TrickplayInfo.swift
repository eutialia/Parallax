import Foundation

/// A single trickplay resolution manifest for one media source: the pixel size of each
/// thumbnail, the sprite-sheet grid dimensions, the total thumbnail count, and the spacing
/// between thumbnails.
public struct TrickplayInfo: Sendable, Hashable, Codable {
    public let width: Int
    public let height: Int
    public let tileWidth: Int
    public let tileHeight: Int
    public let thumbnailCount: Int
    public let intervalMilliseconds: Int

    /// A single thumbnail's address on its sprite sheet, in top-left pixel coordinates.
    public struct TileCell: Sendable, Equatable {
        public let thumbnailIndex: Int
        public let tileIndex: Int
        public let column: Int
        public let row: Int
        public let pixelOriginX: Int
        public let pixelOriginY: Int
        public let pixelWidth: Int
        public let pixelHeight: Int
    }

    public init?(
        width: Int,
        height: Int,
        tileWidth: Int,
        tileHeight: Int,
        thumbnailCount: Int,
        intervalMilliseconds: Int
    ) {
        guard width > 0, height > 0,
              tileWidth > 0, tileHeight > 0,
              thumbnailCount > 0, intervalMilliseconds > 0
        else { return nil }
        self.width = width
        self.height = height
        self.tileWidth = tileWidth
        self.tileHeight = tileHeight
        self.thumbnailCount = thumbnailCount
        self.intervalMilliseconds = intervalMilliseconds
    }

    public var thumbnailsPerTile: Int { tileWidth * tileHeight }

    public var tileCount: Int {
        (thumbnailCount + thumbnailsPerTile - 1) / thumbnailsPerTile
    }

    public var aspectRatio: Double { Double(width) / Double(height) }

    /// The thumbnail cell covering `seconds`, clamped to `[0, thumbnailCount - 1]`.
    public func cell(atSeconds seconds: Double) -> TileCell {
        let clampedSeconds = seconds.isFinite && seconds > 0 ? seconds : 0
        let rawIndex = (clampedSeconds * 1000.0 / Double(intervalMilliseconds)).rounded(.down)
        let bounded = rawIndex >= Double(thumbnailCount - 1)
            ? thumbnailCount - 1
            : max(0, Int(rawIndex))
        let perTile = thumbnailsPerTile
        let tileIndex = bounded / perTile
        let offset = bounded % perTile
        let column = offset % tileWidth
        let row = offset / tileWidth
        return TileCell(
            thumbnailIndex: bounded,
            tileIndex: tileIndex,
            column: column,
            row: row,
            pixelOriginX: column * width,
            pixelOriginY: row * height,
            pixelWidth: width,
            pixelHeight: height
        )
    }

    /// Picks the smallest resolution at least `targetPixelWidth` wide, or the widest available
    /// when every resolution is narrower.
    public static func selectBest(from sets: [TrickplayInfo], targetPixelWidth: Int) -> TrickplayInfo? {
        guard !sets.isEmpty else { return nil }
        let sorted = sets.sorted { $0.width < $1.width }
        return sorted.first { $0.width >= targetPixelWidth } ?? sorted.last
    }
}
