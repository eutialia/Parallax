import CoreGraphics

/// The size a video's picture is stored at and the shape it is shown at, both upright.
public struct PictureShape: Sendable, Hashable {
    /// In pixels.
    public let stored: CGSize
    /// The shown picture's width over its height. A widescreen DVD stores 720×480 and shows 16:9.
    public let aspectRatio: Double

    public init(stored: CGSize, aspectRatio: Double) {
        self.stored = stored
        self.aspectRatio = aspectRatio
    }
}
