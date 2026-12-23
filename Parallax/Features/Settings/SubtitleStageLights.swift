import ParallaxFeatures
import ParallaxPlayback
import ParallaxSubtitles
import SwiftUI

/// The floating subtitle "lights" — a translucent overlay that fades in over EVERYTHING while the
/// Subtitles menu is open (the menu itself is a normal pushed screen). The whole view dims, a soft
/// spotlight pool lifts only the sample cue — and the cue is NOT a mock-up: `SubtitleLivePreview`
/// renders it through the real libass pipeline with the exact override mapping playback pushes, so
/// what the lights show is what plays (size, backing, and the cue's distance from the video's
/// bottom edge — the stage bottom stands in for it). Non-interactive — the dimmed menu stays fully
/// tappable underneath; the cue re-renders live as the user adjusts the style.
/// Observes `SubtitlePreferences.style` inside the overlay window / overlay container so editing
/// subtitle appearance never invalidates `ParallaxApp`, `RootView`, or `WindowOverlay`.
struct LiveSubtitleStageLights: View {
    let preferences: SubtitlePreferences

    var body: some View {
        SubtitleStageLights(style: preferences.style)
    }
}

struct SubtitleStageLights: View {
    let style: SubtitleStyle

    @State private var preview = SubtitleLivePreview()
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let cue = cueLayout(in: size)
            let spotY = min(max(cue.center.y / size.height, StageLights.spotRange.lowerBound), StageLights.spotRange.upperBound) * size.height
            let spotOffsetY = spotY - size.height / 2
            let pool = min(size.width, size.height) * StageLights.spotRadius

            ZStack {
                // Static center-anchored RadialGradients sized to 2× height and translated by
                // `.offset(y:)` — mathematically identical to animating `center: UnitPoint(0.5, y)`
                // down the screen, but animates as a pure GPU layer transform instead of
                // re-resolving `ShapeStyleResolver<RadialGradient>` on every frame (which caused
                // 241 LONG updates / 153 ms / 45 hitches on Apple TV 4K).
                RadialGradient(
                    gradient: .stageDim,
                    center: .center, startRadius: 0, endRadius: pool * StageLights.dimReach
                )
                .frame(width: size.width, height: size.height * 2)
                .offset(y: spotOffsetY)

                // A soft beam of light on the cue.
                RadialGradient(
                    gradient: .stageBeam,
                    center: .center, startRadius: 0, endRadius: pool
                )
                .frame(width: size.width, height: size.height * 2)
                .offset(y: spotOffsetY)
                .blendMode(.plusLighter)

                // Floor pool just under the cue, to seat it. Drawn as a static unit-circle
                // Gaussian RadialGradient stretched via `.scaleEffect` and translated by
                // `.offset(y:)` — eliminates the per-frame `.blur(radius: 26)` offscreen pass
                // while keeping a smooth elliptical glow at every cue height.
                let poolW = size.width / 2 + StageLights.poolSpread
                let poolH = max(StageLights.cueHeight, cue.size.height * StageLights.poolHeight) + StageLights.poolSpread
                let poolY = min(size.height - Space.s8, cue.center.y + cue.size.height * StageLights.poolDrop)
                Circle()
                    .fill(
                        RadialGradient(
                            gradient: .stageFloor,
                            center: .center,
                            startRadius: 0,
                            endRadius: StageLights.poolDrawn / 2
                        )
                    )
                    .frame(width: StageLights.poolDrawn, height: StageLights.poolDrawn)
                    .scaleEffect(x: poolW / StageLights.poolDrawn, y: poolH / StageLights.poolDrawn)
                    .offset(y: poolY - size.height / 2)
                    .blendMode(.plusLighter)

                // The real cue — the renderer's own bitmap, placed at its true
                // distance from the (virtual) video bottom edge.
                if let frame = preview.frame, let image = frame.image {
                    Image(decorative: image, scale: preview.pointScale)
                        // Not `.position`: it would measure from the top of the lights, which reach
                        // half a screen above this one.
                        .offset(x: cue.center.x - size.width / 2, y: cue.center.y - size.height / 2)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            // Motion note: the cue and spotlight glide because the preview
            // wraps its async frame/lift assignments in withAnimation — an
            // .animation(value:) here would be inert, nothing in this subtree
            // changes in the same transaction as `style`.
            .onChange(of: style, initial: true) {
                preview.update(style: style, stageSize: size, displayScale: displayScale, reduceMotion: reduceMotion)
            }
            .onChange(of: size) {
                preview.update(style: style, stageSize: size, displayScale: displayScale, reduceMotion: reduceMotion)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)   // never block the menu underneath
    }

    /// Where the rendered frame sits on the stage: the same transform the player
    /// overlay applies (pixels → points, then the user lift), with the stage's
    /// bottom edge standing in for the virtual video's bottom edge.
    private func cueLayout(in size: CGSize) -> (center: CGPoint, size: CGSize) {
        guard let frame = preview.frame, frame.canvasSize.height > 0, preview.pointScale > 0 else {
            // Nothing rendered yet — aim the spotlight at the tuned rest
            // position (the same metric the render will land on), so the beam
            // doesn't jump when the first frame arrives.
            let rest = size.height - PlayerMetrics.forSurface(size).subtitleBottom - Space.s12
            return (CGPoint(x: size.width / 2, y: rest), CGSize(width: 0, height: StageLights.cueHeight))
        }
        let scale = preview.pointScale
        let cueSize = CGSize(
            width: frame.imageRect.width / scale,
            height: frame.imageRect.height / scale
        )
        let bottomGap = (frame.canvasSize.height - frame.imageRect.maxY) / scale + preview.lift
        let center = CGPoint(
            x: size.width / 2 + (frame.imageRect.midX - frame.canvasSize.width / 2) / scale,
            y: size.height - bottomGap - cueSize.height / 2
        )
        return (center, cueSize)
    }
}

#if DEBUG
/// Lights over a mock menu, so the dim + spotlight + cue read against real content.
/// The cue itself renders asynchronously through the live pipeline — give the
/// preview a beat before judging it.
#Preview("Subtitle stage lights — over menu", traits: .fixedLayout(width: 393, height: 852)) {
    ZStack {
        BackgroundField.style
        SubtitleControlsList(groups: SubtitleOptionGroup.all(for: .standard), onPick: { _ in })
            .frame(maxWidth: 540)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 60)
        SubtitleStageLights(style: .standard.with {
            $0.foreground = .init(red: 1.0, green: 0.93, blue: 0.30)
            $0.fontScale = 1.25
        })
    }
}
#endif
