import SwiftUI
import ParallaxCore

/// One frame of the launch story: field + sketched rings + (light mode) halo
/// and focus-snap flash, with the iris hole cut out so the real app shows
/// through beneath. Pure function of `(storyTime, holdPhase, size, scheme)` —
/// the clock lives in `LaunchRevealHost`, the math in `ParallaxCore`.
struct LaunchStageView: View {
    let storyTime: Double
    let holdPhase: Double?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let frame = LaunchFrame.evaluate(
                storyTime: storyTime,
                holdPhase: holdPhase,
                irisTargetScale: LaunchStageMetrics.irisTargetScale(
                    width: size.width, height: size.height
                )
            )
            Self.draw(frame, in: &context, size: size, palette: .current(for: colorScheme))
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private static func draw(
        _ frame: LaunchFrame,
        in context: inout GraphicsContext,
        size: CGSize,
        palette: LaunchPalette
    ) {
        let unit = LaunchStageMetrics.unit(width: size.width, height: size.height)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let clipRadius = frame.clipRadius * unit

        // Field + feathered iris hole + soft-open lid collapsed into a single pass.
        // Before the iris opens (`clipRadius <= 0`) we paint directly onto `context` with zero
        // offscreen layers. Once the iris opens, one radial alpha mask ramps continuously from
        // `1 - homeOpacity` inside `clipRadius - feather` (the lid) through the feathered rim to
        // `1.0` at and beyond `clipRadius` — mathematically identical to compositing the hard
        // inverse-clipped field, feathered rim, and fading lid separately, while eliminating 3
        // full-screen offscreen passes per frame.
        let fieldRect = Path(CGRect(origin: .zero, size: size))
        let fieldShading = GraphicsContext.Shading.radialGradient(
            palette.fieldGradient,
            center: CGPoint(x: size.width / 2, y: size.height * palette.fieldCenterY),
            startRadius: 0,
            endRadius: max(size.width, size.height) * LaunchDrawing.fieldReach
        )
        if clipRadius <= 0 {
            context.fill(fieldRect, with: fieldShading)
        } else {
            let feather = min(LaunchStageMetrics.irisFeather * unit, clipRadius)
            let holeOpacity = max(0, min(1, frame.homeOpacity))
            let maxCornerRadius = hypot(size.width / 2, size.height / 2)
            if holeOpacity < 1 || (clipRadius - feather) < maxCornerRadius {
                let innerStop = (clipRadius - feather) / clipRadius
                let holePath = Path(ellipseIn: CGRect(
                    x: center.x - clipRadius, y: center.y - clipRadius,
                    width: clipRadius * 2, height: clipRadius * 2
                ))
                // Single offscreen layer using `.destinationOut` over ONLY the iris circle instead
                // of allocating a second full-screen `clipToLayer` mask buffer on every frame.
                context.drawLayer { field in
                    field.fill(fieldRect, with: fieldShading)
                    field.blendMode = .destinationOut
                    field.fill(holePath, with: .radialGradient(
                        Gradient(stops: [
                            .init(color: .maskOpaque.opacity(holeOpacity), location: innerStop),
                            .init(color: .clear, location: 1),
                        ]),
                        center: center, startRadius: 0, endRadius: clipRadius
                    ))
                }
            }
        }

        // Brand halo — sits above the opening hole, like the handoff's layering.
        if let haloGradient = palette.haloGradient, frame.haloOpacity > LaunchDrawing.faintest {
            let radius = LaunchStageMetrics.haloDiameter / 2 * unit
            var layer = context
            layer.opacity = frame.haloOpacity
            layer.fill(
                Path(ellipseIn: CGRect(
                    x: center.x - radius, y: center.y - radius,
                    width: radius * 2, height: radius * 2
                )),
                with: .radialGradient(haloGradient, center: center, startRadius: 0, endRadius: radius)
            )
        }

        let radius = LaunchStageMetrics.ringRadius * unit
        let stroke = StrokeStyle(
            lineWidth: LaunchStageMetrics.mainStrokeWidth * unit,
            lineCap: .round, lineJoin: .round
        )
        // Thin icon understroke in the mono poses, equal partner while chromatic.
        let ghostWidth = LaunchStageMetrics.ghostStrokeWidth
            + (LaunchStageMetrics.mainStrokeWidth - LaunchStageMetrics.ghostStrokeWidth) * frame.colorMix
        let ghostStroke = StrokeStyle(
            lineWidth: ghostWidth * unit,
            lineCap: .round, lineJoin: .round
        )
        let offset = CGSize(
            width: frame.pairOffset.x * unit,
            height: frame.pairOffset.y * unit
        )

        // The rings: only allocate a blur offscreen layer for a blur one can see, and use value
        // copies of `GraphicsContext` for per-ring transforms instead of nested `drawLayer`s.
        let drawRings: (inout GraphicsContext) -> Void = { rings in
            rings.translateBy(x: center.x, y: center.y)
            rings.scaleBy(x: frame.ringScale, y: frame.ringScale)
            rings.translateBy(x: -center.x, y: -center.y)

            // Chromatic sketched pair: the GROUP blends onto the field
            // (screen on ink, multiply on paper); the two lines composite
            // normally with each other inside it, exactly like the handoff's
            // mix-blend-mode group.
            if frame.chromaOpacity > LaunchDrawing.faintest {
                let drawChroma: (inout GraphicsContext) -> Void = { chroma in
                    var main = chroma
                    transformRing(&main, center: center, offset: CGSize(width: -offset.width, height: -offset.height), degrees: -frame.twistDegrees)
                    main.stroke(
                        ringPath(center: center, radius: radius, turns: frame.turns,
                                 wobble: frame.wobble, seed: LaunchStageMetrics.mainSeed,
                                 phase: frame.flowPhase),
                        with: .color(launchLerp(palette.pencil, palette.chromaMain, frame.colorMix)),
                        style: stroke
                    )
                    var ghost = chroma
                    ghost.opacity = palette.ghostOpacity + (1 - palette.ghostOpacity) * frame.colorMix
                    transformRing(&ghost, center: center, offset: offset, degrees: frame.twistDegrees)
                    ghost.stroke(
                        ringPath(center: center, radius: radius, turns: frame.turns,
                                 wobble: frame.wobble * LaunchStageMetrics.ghostWobbleFactor,
                                 seed: LaunchStageMetrics.ghostSeed, phase: -frame.flowPhase),
                        with: .color(launchLerp(palette.pencil, palette.chromaGhost, frame.colorMix)),
                        style: ghostStroke
                    )
                }
                let usesBlend = frame.colorMix > LaunchDrawing.blendOnset && palette.chromaBlend != .normal
                if usesBlend || frame.chromaOpacity < 1 - LaunchDrawing.faintest {
                    var group = rings
                    group.opacity = frame.chromaOpacity
                    if usesBlend { group.blendMode = palette.chromaBlend }
                    group.drawLayer(content: drawChroma)
                } else {
                    drawChroma(&rings)
                }
            }

            // The merged outcome ring — a single near-clean line in the icon's
            // pencil color. Zero until the merge moment, never earlier.
            if frame.mergedOpacity > LaunchDrawing.faintest {
                var merged = rings
                merged.opacity = frame.mergedOpacity
                merged.stroke(
                    ringPath(center: center, radius: radius, turns: frame.turns,
                             wobble: frame.trackWobble * LaunchStageMetrics.mergedWobbleFactor,
                             seed: LaunchStageMetrics.mainSeed, phase: 0),
                    with: .color(launchColor(palette.pencil)),
                    style: stroke
                )
            }
        }
        if frame.ringBlur > LaunchDrawing.leastBlur {
            let blurRadius = frame.ringBlur * unit
            // Clip the blur layer to the rings' own scaled bounds and the blur's spread so a 4K TV
            // doesn't blur 8M empty pixels around a centered ring.
            let halfExtent = (radius + max(abs(offset.width), abs(offset.height)) + stroke.lineWidth + LaunchDrawing.wobbleRoom * unit)
                * frame.ringScale + blurRadius * LaunchDrawing.blurSpread
            let blurBounds = CGRect(
                x: center.x - halfExtent, y: center.y - halfExtent,
                width: halfExtent * 2, height: halfExtent * 2
            ).intersection(CGRect(origin: .zero, size: size))
            if !blurBounds.isEmpty {
                context.drawLayer { rings in
                    rings.clip(to: Path(blurBounds))
                    rings.addFilter(.blur(radius: blurRadius))
                    drawRings(&rings)
                }
            }
        } else {
            var rings = context
            drawRings(&rings)
        }

        // Focus-snap bloom at the merge (light mode only) — above the rings,
        // outside their blur/scale layer; only `flashScale` sizes it.
        if let flashGradient = palette.flashGradient, frame.flashOpacity > LaunchDrawing.faintest {
            let radius = LaunchStageMetrics.flashDiameter / 2 * unit * frame.flashScale
            var layer = context
            layer.opacity = frame.flashOpacity
            layer.fill(
                Path(ellipseIn: CGRect(
                    x: center.x - radius, y: center.y - radius,
                    width: radius * 2, height: radius * 2
                )),
                with: .radialGradient(flashGradient, center: center, startRadius: 0, endRadius: radius)
            )
        }
    }

    /// SVG `translate(±offset) rotate(±twist around center)` — the per-ring
    /// parallax transform from the handoff, ported operation-for-operation.
    private static func transformRing(
        _ context: inout GraphicsContext, center: CGPoint, offset: CGSize, degrees: Double
    ) {
        context.translateBy(x: offset.width, y: offset.height)
        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: .degrees(degrees))
        context.translateBy(x: -center.x, y: -center.y)
    }

    private static func ringPath(
        center: CGPoint, radius: Double, turns: Double,
        wobble: Double, seed: Double, phase: Double
    ) -> Path {
        let points = LaunchRingGeometry.points(
            center: SIMD2(center.x, center.y), radius: radius,
            turns: turns, wobble: wobble, seed: seed, phase: phase
        )
        var path = Path()
        path.move(to: CGPoint(x: points[0].x, y: points[0].y))
        for point in points.dropFirst() {
            path.addLine(to: CGPoint(x: point.x, y: point.y))
        }
        return path
    }
}

// MARK: - Diagnostic previews
//
// Frozen story beats for pixel comparison against the handoff prototype
// (which freezes the same instants via its `__lxApply` hook). Permanent
// assets — keep them in sync with the spec's timeline table.

#Preview("Icon open — t 0.15") {
    LaunchStageView(storyTime: 0.15, holdPhase: nil)
}

// Mid focus-pull: the blur track's single continuous 8 → 0 ramp, sampled where
// it's still visibly soft (≈3.6). It must reach EXACTLY 0 by the hold below.
#Preview("Focus pull — t 0.45") {
    LaunchStageView(storyTime: 0.45, holdPhase: nil)
}

#Preview("Chromatic crossfade — t 0.80") {
    LaunchStageView(storyTime: 0.80, holdPhase: nil)
}

#Preview("Sync hold — mid breath") {
    LaunchStageView(storyTime: 0.9, holdPhase: 0.3)
}

#Preview("Merge snap — t 2.06") {
    LaunchStageView(storyTime: 2.06, holdPhase: nil)
}

// Moved 2.64 → 2.61: with the iris starting at 2.42 the lid's true half-fade
// (homeOp ≈ 0.5) lands here, and the hole beneath it is already open.
#Preview("Iris soft-open — t 2.61 (lid half-faded over green)") {
    ZStack {
        Color.green.ignoresSafeArea()
        LaunchStageView(storyTime: 2.61, holdPhase: nil)
    }
}

#Preview("Iris opening — t 2.85 (checker reveals hole)") {
    ZStack {
        // High-contrast underlay so the reveal hole — and the feathered rim
        // ramping into it — is unmistakable.
        Color.green.ignoresSafeArea()
        LaunchStageView(storyTime: 2.85, holdPhase: nil)
    }
}

#Preview("Blur-out tail — t 3.30") {
    ZStack {
        Color.green.ignoresSafeArea()
        LaunchStageView(storyTime: 3.30, holdPhase: nil)
    }
}
