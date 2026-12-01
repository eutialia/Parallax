import Foundation
import CoreGraphics
import ParallaxPlayback
import ParallaxSubtitles

/// A converted cue's look as the app tunes it per device, in points: its size, and how far it
/// rests from the bottom and the sides of the screen.
nonisolated public struct SubtitleCueTuning: Equatable, Sendable {
    public let pointSize: Double
    public let bottom: Double
    public let insetX: Double

    public init(pointSize: Double, bottom: Double, insetX: Double) {
        self.pointSize = pointSize
        self.bottom = bottom
        self.insetX = insetX
    }
}

extension SubtitleStyle {
    /// The user's style as the renderer's override for a converted track drawn on a canvas of
    /// `canvas` points. The one source for the player and the settings preview, so the preview
    /// cannot drift from what plays.
    ///
    /// - The tuned size, times the user's scale, is remapped onto the synthesized script's font
    ///   base, a fraction of the canvas height.
    /// - The font's own win box is multiplied back: libass sizes VSFilter-style by dividing the
    ///   style size by that box, so without it the size that renders is ~14% under the size tuned.
    /// - The tuned rest position becomes script-unit margins for this canvas. The synthesized
    ///   script's own margin is proportional (5% of the canvas), which parked default cues ~15pt
    ///   off an iPhone's landscape bottom, inside the home-indicator band.
    ///
    /// The ring is the synthesized script's own, which libass scales with the font scale exactly
    /// as it scales the glyphs.
    ///
    /// The family stays the design bucket's own mapping, where the sans bucket has no libass name
    /// override: the synthesized script already names that family in its style.
    ///
    /// The serif design is weight 600 everywhere, and one style-level Bold is all it takes:
    /// libass only synthesizes bold when the request beats the face's own weight by a margin, so
    /// the real Noto Serif SemiBold Latin stays as drawn and every Regular-only script face is
    /// emboldened.
    nonisolated public func convertedRendererOverride(canvas: CGSize, tuning: SubtitleCueTuning) -> SubtitleStyleOverride {
        let scriptPoints = canvas.height * SubtitleRenderer.convertedScriptFontFraction
        let size = scriptPoints > 0 ? (tuning.pointSize * fontScale) / scriptPoints : fontScale
        let playRes = SubtitleRenderer.convertedScriptPlayRes
        return SubtitleStyleOverride(
            fontFamily: fontDesign.rendererFamily,
            fontScale: size * SubtitleFontMetrics.emBoxFactor(forFamily: fontDesign.resolvedRendererFamily),
            primaryColor: SubtitleColor(
                red: foreground.red, green: foreground.green,
                blue: foreground.blue, alpha: foreground.alpha
            ),
            bold: fontDesign == .serif,
            opaqueBox: background == .opaqueBox,
            marginVertical: canvas.height > 0 ? tuning.bottom / canvas.height * playRes.height : nil,
            marginHorizontal: canvas.width > 0 ? tuning.insetX / canvas.width * playRes.width : nil
        )
    }
}

extension SubtitleFontDesign {
    /// The bundled Latin face this design bucket renders through; every other
    /// script is reached from it by the renderer's per-run tagging.
    /// `nil` for sans: that IS the renderer's default family, and leaving the
    /// override's font-name field unset keeps libass' FONT_NAME bit off for
    /// converted cues whose synthesized style already names it.
    nonisolated public var rendererFamily: String? {
        switch self {
        case .sansSerif: nil
        case .serif: SubtitleFontBundle.serifCueFamily
        }
    }

    /// The same mapping with the sans bucket resolved — for callers that need a
    /// real family name, which is what the CJK font plan is built around.
    nonisolated public var resolvedRendererFamily: String {
        rendererFamily ?? SubtitleFontBundle.sansFamily
    }
}
