import CoreGraphics
import ParallaxCore
import ParallaxPlayback
import ParallaxSubtitles

/// Where a sidecar track is drawn on the video surface, chosen by who wrote it.
///
/// A converted SRT/VTT track is ours, so its cells map to the device: it draws on the whole
/// surface with no storage size (storage == frame keeps libass' pixel aspect at 1), cell 2 is the
/// screen bottom, a letterboxed portrait drops cues into the black band, and playback matches the
/// settings preview in every orientation. The user's lift raises it.
///
/// An authored ASS/SSA track draws on the rect the picture occupies, aspect-fit as the video
/// renders, with the video's native storage size, so `\pos` and the author's cells land on the
/// picture features they were typeset against. Nothing lifts it. Unknown video dimensions put it
/// on the whole surface.
nonisolated public struct SubtitlePlacement: Equatable, Sendable {
    /// The render canvas, in surface points.
    public let canvas: SubtitleDriver.Canvas
    /// Points the frame is raised above where the renderer put it.
    public let lift: CGFloat

    /// - Parameters:
    ///   - format: the shown track's format; nil while none is shown.
    ///   - video: the video's picture, when the source reports its size.
    ///   - liftRatio: the user's lift as a fraction of the surface height.
    public init(format: SubtitleSourceFormat?, surface: CGSize, video: PictureShape?, liftRatio: Double) {
        let whole = CGRect(origin: .zero, size: surface)
        guard format?.needsConversion != true else {
            canvas = SubtitleDriver.Canvas(rect: whole, storage: nil)
            lift = liftRatio * surface.height
            return
        }
        canvas = SubtitleDriver.Canvas(
            rect: video.map { Self.rect(of: $0, in: surface) } ?? whole, storage: video?.stored)
        lift = 0
    }

    private static func rect(of video: PictureShape, in surface: CGSize) -> CGRect {
        let height = min(surface.height, surface.width / video.aspectRatio)
        let size = CGSize(width: height * video.aspectRatio, height: height)
        return CGRect(
            x: (surface.width - size.width) / 2, y: (surface.height - size.height) / 2,
            width: size.width, height: size.height
        )
    }
}

extension PlayerViewModel {
    /// Where the shown sidecar track draws on a video surface `surface` points in size.
    public func subtitlePlacement(on surface: CGSize, style: SubtitleStyle) -> SubtitlePlacement {
        SubtitlePlacement(
            format: sidecarSubtitleInfo?.format, surface: surface,
            video: picture, liftRatio: style.verticalOffsetRatio
        )
    }

    /// Pushes `style` for the canvas the shown track draws on. Converted SRT/VTT takes it;
    /// authored ASS/SSA keeps its own.
    public func applySubtitleAppearance(_ style: SubtitleStyle, on surface: CGSize, tuning: SubtitleCueTuning) {
        applySubtitleAppearance(converted: style.convertedRendererOverride(
            canvas: subtitlePlacement(on: surface, style: style).canvas.rect.size, tuning: tuning
        ))
    }
}
