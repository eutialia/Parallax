import CoreGraphics
import ParallaxCoreTestSupport
import ParallaxFeatures
import ParallaxPlayback
import ParallaxSubtitles
import Testing

/// Where a subtitle track is drawn on the video surface, and the look a converted one is given
/// there, over generated surfaces, videos, styles and tuned sizes.
@Suite("Subtitle placement")
struct SubtitlePlacementProperties {
    private static let cases = 2000

    /// Phone, iPad and television surfaces in both orientations, odd fractional sizes, slivers
    /// and an empty one, as a window passes through before it is laid out.
    private static func surface(_ random: inout SeededGenerator) -> CGSize {
        let known = [CGSize(width: 393, height: 852), CGSize(width: 852, height: 393), CGSize(width: 768, height: 1024),
                     CGSize(width: 1366, height: 1024), CGSize(width: 1920, height: 1080), CGSize(width: 1, height: 900)]
        return switch Int.random(in: 0..<4, using: &random) {
        case 0: known.randomElement(using: &random)!
        case 1: .zero
        default: CGSize(width: Double.random(in: 1...3000, using: &random), height: Double.random(in: 1...3000, using: &random))
        }
    }

    /// Widescreen, scope, 4:3 and anamorphic storage sizes, and arbitrary ones.
    private static func video(_ random: inout SeededGenerator) -> CGSize {
        let known = [CGSize(width: 1920, height: 1080), CGSize(width: 3840, height: 1608), CGSize(width: 1440, height: 1080),
                     CGSize(width: 720, height: 480), CGSize(width: 1080, height: 1920)]
        return Bool.random(using: &random)
            ? known.randomElement(using: &random)!
            : CGSize(width: Double(Int.random(in: 1...8000, using: &random)), height: Double(Int.random(in: 1...8000, using: &random)))
    }

    /// A video size no picture can be fitted to: unknown, or a dimension of zero.
    private static func unknownVideo(_ random: inout SeededGenerator) -> CGSize? {
        [nil, CGSize(width: 0, height: 1080), CGSize(width: 1920, height: 0), .zero].randomElement(using: &random)!
    }

    private static func liftRatio(_ random: inout SeededGenerator) -> Double {
        [0, 0.03, 0.06, 0.12, 0.5].randomElement(using: &random)!
    }

    private static func close(_ a: Double, _ b: Double, scale: Double = 1) -> Bool {
        abs(a - b) <= 1e-9 * max(1, abs(scale), abs(b))
    }

    @Test("an authored track draws on the picture: centred in the surface, the video's shape, as large as fits inside it, with the video's own size as storage, and my lift never moves it")
    func authoredDrawsOnThePicture() {
        var random = SeededGenerator(seed: 0x5055_4354)
        for _ in 0..<Self.cases {
            let format = [SubtitleSourceFormat.ass, .ssa, nil].randomElement(using: &random)!
            let surface = Self.surface(&random)
            let video = Self.video(&random)

            let placement = SubtitlePlacement(format: format, surface: surface, video: video, liftRatio: Self.liftRatio(&random))
            let rect = placement.canvas.rect
            let scale = max(surface.width, surface.height)

            #expect(placement.canvas.storage == video)
            #expect(placement.lift == 0)
            guard surface != .zero else {
                #expect(rect == .zero)
                continue
            }
            #expect(Self.close(rect.midX, surface.width / 2, scale: scale) && Self.close(rect.midY, surface.height / 2, scale: scale),
                    "\(rect) in \(surface)")
            #expect(Self.close(rect.width * video.height, rect.height * video.width, scale: rect.width * video.height),
                    "\(rect) for \(video)")
            #expect(rect.minX >= -1e-9 * scale && rect.minY >= -1e-9 * scale
                    && rect.maxX <= surface.width + 1e-9 * scale && rect.maxY <= surface.height + 1e-9 * scale,
                    "\(rect) outside \(surface)")
            #expect(Self.close(rect.width, surface.width, scale: scale) || Self.close(rect.height, surface.height, scale: scale),
                    "\(rect) could be larger in \(surface)")
        }
    }

    @Test("an authored track on a video whose size is unknown draws on the whole surface with no storage, and my lift never moves it")
    func authoredOnAnUnknownVideoDrawsOnTheSurface() {
        var random = SeededGenerator(seed: 0x534D_42)
        for _ in 0..<Self.cases {
            let surface = Self.surface(&random)

            let placement = SubtitlePlacement(
                format: [.ass, .ssa, nil].randomElement(using: &random)!, surface: surface,
                video: Self.unknownVideo(&random), liftRatio: Self.liftRatio(&random))

            #expect(placement.canvas == SubtitleDriver.Canvas(rect: CGRect(origin: .zero, size: surface), storage: nil))
            #expect(placement.lift == 0)
        }
    }

    @Test("a converted track draws on the whole surface with no storage, whatever the video, and rises by my lift as a share of the surface height")
    func convertedDrawsOnTheSurfaceAndRises() {
        var random = SeededGenerator(seed: 0x5352_54)
        for _ in 0..<Self.cases {
            let surface = Self.surface(&random)
            let ratio = Self.liftRatio(&random)

            let placement = SubtitlePlacement(
                format: [.srt, .vtt].randomElement(using: &random)!, surface: surface,
                video: Bool.random(using: &random) ? Self.video(&random) : Self.unknownVideo(&random), liftRatio: ratio)

            #expect(placement.canvas == SubtitleDriver.Canvas(rect: CGRect(origin: .zero, size: surface), storage: nil))
            #expect(Double(placement.lift) == ratio * Double(surface.height))
        }
    }

    private static func style(_ random: inout SeededGenerator) -> SubtitleStyle {
        let channel = { (random: inout SeededGenerator) in [0, 0.3, 0.92, 1].randomElement(using: &random)! }
        return SubtitleStyle(
            foreground: .init(red: channel(&random), green: channel(&random), blue: channel(&random),
                              alpha: [1, 0.9, 0.5].randomElement(using: &random)!),
            fontScale: [0.5, 0.75, 1, 1.0004, 1.5, 2].randomElement(using: &random)!,
            fontDesign: SubtitleFontDesign.allCases.randomElement(using: &random)!,
            background: SubtitleBackground.allCases.randomElement(using: &random)!,
            verticalOffsetRatio: Self.liftRatio(&random)
        )
    }

    /// The phone, iPad and television tunings, and arbitrary ones.
    private static func tuning(_ random: inout SeededGenerator) -> SubtitleCueTuning {
        let known = [SubtitleCueTuning(pointSize: 20, bottom: 48, insetX: 32), SubtitleCueTuning(pointSize: 22.75, bottom: 48, insetX: 32),
                     SubtitleCueTuning(pointSize: 46, bottom: 64, insetX: 80)]
        return Bool.random(using: &random)
            ? known.randomElement(using: &random)!
            : SubtitleCueTuning(pointSize: .random(in: 8...80, using: &random), bottom: .random(in: 0...120, using: &random),
                                insetX: .random(in: 0...120, using: &random))
    }

    private static func canvas(_ random: inout SeededGenerator) -> CGSize {
        Int.random(in: 0..<8, using: &random) == 0
            ? [CGSize.zero, CGSize(width: 0, height: 400), CGSize(width: 700, height: 0)].randomElement(using: &random)!
            : CGSize(width: Double.random(in: 1...3000, using: &random), height: Double.random(in: 1...3000, using: &random))
    }

    @Test("a converted cue renders at the tuned size times my scale on any canvas, the font's own box multiplied back in, and before the canvas has a height it keeps my scale on the box")
    func convertedCueRendersAtTheTunedSize() throws {
        var random = SeededGenerator(seed: 0x5349_5A45)
        for _ in 0..<Self.cases {
            let style = Self.style(&random)
            let tuning = Self.tuning(&random)
            let canvas = Self.canvas(&random)
            let box = SubtitleFontMetrics.emBoxFactor(forFamily: style.fontDesign.resolvedRendererFamily)

            let scale = try #require(style.convertedRendererOverride(canvas: canvas, tuning: tuning).fontScale)

            let rendered = scale / box * canvas.height * SubtitleRenderer.convertedScriptFontFraction
            #expect(canvas.height > 0 ? Self.close(rendered, tuning.pointSize * style.fontScale) : scale == style.fontScale * box,
                    "\(style.fontDesign) at \(style.fontScale) on \(canvas) for \(tuning)")
        }
    }

    @Test("a converted cue rests the tuned distance from the bottom and the sides of any canvas, and before the canvas has that dimension it keeps the script's own margin")
    func convertedCueRestsAtTheTunedMargins() throws {
        var random = SeededGenerator(seed: 0x4D41_5247)
        let playRes = SubtitleRenderer.convertedScriptPlayRes
        for _ in 0..<Self.cases {
            let tuning = Self.tuning(&random)
            let canvas = Self.canvas(&random)

            let override = Self.style(&random).convertedRendererOverride(canvas: canvas, tuning: tuning)

            if canvas.height > 0 {
                let bottom = try #require(override.marginVertical) / playRes.height * canvas.height
                #expect(Self.close(bottom, tuning.bottom), "\(bottom) for \(tuning.bottom) on \(canvas)")
            } else {
                #expect(override.marginVertical == nil)
            }
            if canvas.width > 0 {
                let side = try #require(override.marginHorizontal) / playRes.width * canvas.width
                #expect(Self.close(side, tuning.insetX), "\(side) for \(tuning.insetX) on \(canvas)")
            } else {
                #expect(override.marginHorizontal == nil)
            }
        }
    }

    @Test("a converted cue takes my colour and my backing, the serif design draws bold, and the sans design names no family of its own")
    func convertedCueTakesMyLook() {
        var random = SeededGenerator(seed: 0x4C4F_4F4B)
        for _ in 0..<Self.cases {
            let style = Self.style(&random)

            let override = style.convertedRendererOverride(canvas: Self.canvas(&random), tuning: Self.tuning(&random))

            let fill = style.foreground
            #expect(override.primaryColor == SubtitleColor(red: fill.red, green: fill.green, blue: fill.blue, alpha: fill.alpha))
            #expect(override.opaqueBox == (style.background == .opaqueBox))
            #expect(override.bold == (style.fontDesign == .serif))
            #expect(override.fontFamily == (style.fontDesign == .serif ? SubtitleFontBundle.serifCueFamily : nil))
        }
    }
}
