import SwiftUI
import UIKit
import ParallaxFeatures
import ParallaxPlayback
import ParallaxSubtitles

/// Draws the client-rendered subtitle bitmap over the video surface, synced to the
/// engine clock (`PlaybackEngine.currentTime`).
///
/// Active whenever `PlayerViewModel.subtitleRenderer` is set — the libass-backed
/// `ParallaxSubtitles` engine loaded with a sidecar track:
/// - Transcode: the correctly-timed sidecar instead of the in-manifest HLS WebVTT,
///   whose `X-TIMESTAMP-MAP` drifts on fMP4 segments (jellyfin/jellyfin#16647).
/// - Direct-play external subs: fetched and rendered here, so they take the same
///   renderer and fonts as every other text subtitle.
///
/// Authored ASS/SSA renders with its creator styling and positioning (9-cell
/// alignment, `\pos` signs) — only its typefaces are swapped for bundled ones, at
/// load; SRT/VTT is converted to ASS events and takes the user's `SubtitleStyle`.
/// Embedded subs the engine renders itself (AVKit legible) leave `subtitleRenderer` nil,
/// so this overlay draws nothing for them.
struct SubtitleOverlayView: View {
    let vm: PlayerViewModel
    /// User subtitle appearance. Pushed into the renderer via
    /// `PlayerViewModel.applySubtitleAppearance`, which drops it for authored
    /// tracks. Injected at the app root, inherited here through both the iOS
    /// player overlay host and the tvOS `fullScreenCover`.
    @Environment(SubtitlePreferences.self) private var subtitlePrefs
    @Environment(\.displayScale) private var displayScale

    @State private var driver = SubtitleDriver()
    /// The video surface size, captured via `onGeometryChange` instead of a
    /// `GeometryReader` (which greedily expands and re-runs its closure every frame).
    /// The render canvas derives from it; the first cue only appears once playback is
    /// live, by which point the size is already latched.
    @State private var surfaceSize: CGSize = .zero

    var body: some View {
        // The geometry anchor must be a view that ALWAYS lays out. Hanging
        // `onGeometryChange` off `SubtitleFrameView` itself deadlocks the pipeline:
        // frameless, its `if let` body collapses to nothing, the callback never
        // fires, `surfaceSize` stays .zero — and a zero canvas means the renderer
        // is never asked for a frame, so it stays frameless forever.
        Color.clear
            .onGeometryChange(for: CGSize.self) { $0.size } action: { surfaceSize = $0 }
            .overlay(alignment: .topLeading) {
                SubtitleFrameView(
                    frame: driver.shownFrame,
                    pointScale: displayScale,
                    canvasOrigin: placement.canvas.rect.origin,
                    lift: placement.lift
                )
            }
            // Opt into full-bleed like the video host: PlayerView no longer applies a
            // blanket .ignoresSafeArea(), so without this the canvas would be inset by
            // the safe area and every cue would land above the home indicator band.
            .ignoresSafeArea()
            .allowsHitTesting(false)
        // Keyed on both display scale and renderer presence: when no client subtitle renderer is
        // active (subtitles off or AVKit-embedded), the task clears any stale frame and returns
        // immediately instead of spinning a 15 Hz MainActor polling loop for the entire film.
        // An environment scale change (external display, Stage Manager move) still restarts it.
        .task(id: DriveKey(displayScale: displayScale, hasRenderer: vm.subtitleRenderer != nil)) {
            if vm.subtitleRenderer != nil {
                await drive()
            } else {
                driver.clear()
            }
        }
        .onChange(of: subtitlePrefs.style) { pushAppearance() }
    }

    private struct DriveKey: Equatable {
        let displayScale: CGFloat
        let hasRenderer: Bool
    }

    private var placement: SubtitlePlacement {
        vm.subtitlePlacement(on: surfaceSize, style: subtitlePrefs.style)
    }

    private func pushAppearance() {
        vm.applySubtitleAppearance(
            subtitlePrefs.style, on: surfaceSize,
            tuning: PlayerMetrics.forSurface(surfaceSize).subtitleCue
        )
    }

    private func drive() async {
        pushAppearance()
        await driver.run(vm.subtitleFeed, scale: displayScale) {
            placement.canvas
        } onCanvasPushed: {
            // The converted-track font mapping depends on the canvas height.
            pushAppearance()
        }
    }
}

/// Pure placement of a rendered subtitle frame: `imageRect` is in canvas PIXELS with
/// a TOP-LEFT, y-down origin (libass' convention — which matches SwiftUI's), so the
/// transform is pixels → points via the display scale, then a shift by the canvas
/// origin (the video picture's rect inside the surface). Extracted from the overlay
/// so placement math is previewable/testable without a live renderer.
struct SubtitleFrameView: View {
    let frame: SubtitleFrame?
    /// Canvas pixels per point — the display scale the canvas was configured with.
    let pointScale: CGFloat
    /// Where the canvas (video picture rect) starts inside the surface, in points.
    var canvasOrigin: CGPoint = .zero
    /// Points to raise the whole frame (user lift, converted formats only).
    let lift: CGFloat

    var body: some View {
        if let frame, let image = frame.image, pointScale > 0 {
            Image(decorative: image, scale: pointScale)
                .offset(
                    x: canvasOrigin.x + frame.imageRect.minX / pointScale,
                    y: canvasOrigin.y + frame.imageRect.minY / pointScale - lift
                )
        }
    }
}

extension Color {
    init(_ rgba: SubtitleStyle.RGBA) {
        self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }
}

/// Placement probe for `SubtitleFrameView`: a synthetic frame whose `imageRect` puts a
/// red block at the TOP-CENTER of a 390×260pt canvas (@3x pixels, libass' y-down
/// top-left origin). Rendered correctly, the block hugs the top edge, horizontally
/// centered — if it lands at the bottom or off-center, the pixel→point transform or
/// origin convention regressed. The green hairline marks the canvas midline.
#Preview("Frame placement — top-center probe", traits: .fixedLayout(width: 390, height: 260)) {
    let scale: CGFloat = 3
    let rect = CGRect(x: (390 * scale - 240) / 2, y: 24, width: 240, height: 90)
    let image: CGImage? = {
        let ctx = CGContext(
            data: nil, width: 240, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        ctx?.setFillColor(CGColor(red: 0.9, green: 0.15, blue: 0.2, alpha: 1))
        ctx?.fill(CGRect(x: 0, y: 0, width: 240, height: 90))
        return ctx?.makeImage()
    }()
    return ZStack(alignment: .topLeading) {
        Color(white: 0.14)
        Rectangle().fill(.green).frame(width: 1).frame(maxWidth: .infinity, alignment: .center)
        SubtitleFrameView(
            frame: SubtitleFrame(
                image: image,
                imageRect: rect,
                canvasSize: CGSize(width: 390 * scale, height: 260 * scale)
            ),
            pointScale: scale,
            lift: 0
        )
    }
    .ignoresSafeArea()
}

/// Letterbox probe: the canvas is the video PICTURE rect (yellow outline, inset 40pt
/// top/bottom), not the surface — the same red top-center block must now hug the
/// yellow rect's top edge, 40pt below the surface top. If it sticks to the surface
/// top instead, the `canvasOrigin` shift regressed.
#Preview("Frame placement — letterboxed canvas probe", traits: .fixedLayout(width: 390, height: 260)) {
    let scale: CGFloat = 3
    let videoRect = CGRect(x: 0, y: 40, width: 390, height: 180)
    let rect = CGRect(x: (390 * scale - 240) / 2, y: 12, width: 240, height: 60)
    let image: CGImage? = {
        let ctx = CGContext(
            data: nil, width: 240, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        ctx?.setFillColor(CGColor(red: 0.9, green: 0.15, blue: 0.2, alpha: 1))
        ctx?.fill(CGRect(x: 0, y: 0, width: 240, height: 60))
        return ctx?.makeImage()
    }()
    return ZStack(alignment: .topLeading) {
        Color(white: 0.14)
        Rectangle().strokeBorder(.yellow, lineWidth: 1)
            .frame(width: videoRect.width, height: videoRect.height)
            .offset(x: videoRect.minX, y: videoRect.minY)
        SubtitleFrameView(
            frame: SubtitleFrame(
                image: image,
                imageRect: rect,
                canvasSize: CGSize(width: videoRect.width * scale, height: videoRect.height * scale)
            ),
            pointScale: scale,
            canvasOrigin: videoRect.origin,
            lift: 0
        )
    }
    .ignoresSafeArea()
}

