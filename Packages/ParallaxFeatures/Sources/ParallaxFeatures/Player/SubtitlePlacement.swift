import CoreGraphics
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
/// picture features they were typeset against. Nothing lifts it. Unknown video dimensions (SMB)
/// put it on the whole surface.
nonisolated public struct SubtitlePlacement: Equatable, Sendable {
    /// The render canvas, in surface points.
    public let canvas: SubtitleDriver.Canvas
    /// Points the frame is raised above where the renderer put it.
    public let lift: CGFloat

    /// - Parameters:
    ///   - format: the shown track's format; nil while none is shown.
    ///   - video: the video's native dimensions, when the source reports them.
    ///   - liftRatio: the user's lift as a fraction of the surface height.
    public init(format: SubtitleSourceFormat?, surface: CGSize, video: CGSize?, liftRatio: Double) {
        let whole = CGRect(origin: .zero, size: surface)
        guard format?.needsConversion != true else {
            canvas = SubtitleDriver.Canvas(rect: whole, storage: nil)
            lift = liftRatio * surface.height
            return
        }
        let storage = video.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
        canvas = SubtitleDriver.Canvas(rect: storage.map { Self.picture(of: $0, in: surface) } ?? whole, storage: storage)
        lift = 0
    }

    private static func picture(of video: CGSize, in surface: CGSize) -> CGRect {
        guard surface != .zero else { return .zero }
        let fit = min(surface.width / video.width, surface.height / video.height)
        let size = CGSize(width: video.width * fit, height: video.height * fit)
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
            video: videoStorageSize, liftRatio: style.verticalOffsetRatio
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
