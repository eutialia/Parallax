import CoreGraphics
import Foundation
import ImageIO
import ParallaxCoreTestSupport
import Testing
import UniformTypeIdentifiers
@testable import ParallaxCore

/// The scrub bar's accent, read from a poster's encoded bytes as the player reads it, and the two
/// pure steps it is made of: RGB to HSB, and the repair that makes a hue legible over video.
@Suite("What accent a poster gives the scrub bar")
struct ArtworkAccentProperties {
    private static let runs = 300

    /// Hue distance around the wheel, so 0.99 and 0.01 are near.
    private static func distance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 1)
        return min(d, 1 - d)
    }

    /// HSB to RGB by the textbook formula, the inverse `hsb` has to agree with.
    private static func rgb(_ c: AccentHSB) -> (red: Double, green: Double, blue: Double) {
        let h = c.hue * 6, chroma = c.brightness * c.saturation
        let x = chroma * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let m = c.brightness - chroma
        let (r, g, b): (Double, Double, Double) = switch Int(h) % 6 {
        case 0: (chroma, x, 0)
        case 1: (x, chroma, 0)
        case 2: (0, chroma, x)
        case 3: (0, x, chroma)
        case 4: (x, 0, chroma)
        default: (chroma, 0, x)
        }
        return (r + m, g + m, b + m)
    }

    /// A hue on a sextant's edge as often as inside one, and either side of red's wrap.
    private static func hue(_ random: inout SeededGenerator) -> Double {
        switch Int.random(in: 0..<4, using: &random) {
        case 0: Double(Int.random(in: 0..<6, using: &random)) / 6
        case 1: Gen.pick([0.001, 0.999, 0.98, 0.02], &random)
        default: Double.random(in: 0..<1, using: &random)
        }
    }

    @Test("RGB reads back as the hue, saturation and brightness it was made from, and a grey has no saturation and a defined hue")
    func hsbReadsBack() {
        var random = SeededGenerator(seed: 0x4E5B)
        for _ in 0..<Self.runs {
            let made = AccentHSB(hue: Self.hue(&random), saturation: Double.random(in: 0.01...1, using: &random),
                                 brightness: Double.random(in: 0.01...1, using: &random))
            let (r, g, b) = Self.rgb(made)
            let read = ArtworkAccent.hsb(red: r, green: g, blue: b)
            #expect(Self.distance(read.hue, made.hue) < 1e-9 && read.hue >= 0 && read.hue < 1, "\(made) → \(read)")
            #expect(abs(read.saturation - made.saturation) < 1e-9 && abs(read.brightness - made.brightness) < 1e-9, "\(made) → \(read)")

            let level = Gen.pick([0, 1, Double.random(in: 0...1, using: &random)], &random)
            #expect(ArtworkAccent.hsb(red: level, green: level, blue: level) == AccentHSB(hue: 0, saturation: 0, brightness: level))
        }
    }

    /// A channel value at, just under, or just over each edge of the band, or anywhere.
    private static func channel(edges: [Double], _ random: inout SeededGenerator) -> Double {
        switch Int.random(in: 0..<3, using: &random) {
        case 0: Gen.pick(edges, &random)
        case 1: min(max(Gen.pick(edges, &random) + Gen.pick([-1e-9, 1e-9], &random), 0), 1)
        default: Double.random(in: 0...1, using: &random)
        }
    }

    /// A deep maroon comes back a lighter red, never another colour; a grey has no hue to give,
    /// and inventing one from noise would paint each episode of a black-and-white show differently.
    @Test("a hue too grey to name is refused; any other keeps its hue and has each channel outside the legible band moved to the band's edge, and no other")
    func normalization() {
        var random = SeededGenerator(seed: 0xBA4D)
        let saturations = [0, ArtworkAccent.graySaturationFloor, ArtworkAccent.saturationFloor, ArtworkAccent.saturationCeiling, 1]
        let brightnesses = [0, ArtworkAccent.brightnessFloor, 1]
        for _ in 0..<Self.runs {
            let raw = AccentHSB(hue: Self.hue(&random), saturation: Self.channel(edges: saturations, &random),
                                brightness: Self.channel(edges: brightnesses, &random))
            let out = ArtworkAccent.normalized(raw)
            guard raw.saturation >= ArtworkAccent.graySaturationFloor else {
                #expect(out == nil, "\(raw)")
                continue
            }
            let saturation = min(max(raw.saturation, ArtworkAccent.saturationFloor), ArtworkAccent.saturationCeiling)
            let brightness = max(raw.brightness, ArtworkAccent.brightnessFloor)
            #expect(out == AccentHSB(hue: raw.hue, saturation: saturation, brightness: brightness), "\(raw)")
        }
    }

    // MARK: - From encoded bytes

    /// One horizontal band of a drawn poster.
    private struct Band {
        var rows: Int
        var color: AccentHSB
        var alpha: Double = 1
    }

    private static let side = 128, sampleRows = 16

    /// PNG bytes of `bands`, laid bottom to top, each `rows` sixteenths of the height so its
    /// edge falls on a row of the sampling grid. Lossless, so the colour is the one drawn.
    private static func png(_ bands: [Band]) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        var y = 0
        for band in bands {
            let (r, g, b) = rgb(band.color)
            context.setFillColor(red: r, green: g, blue: b, alpha: band.alpha)
            let height = band.rows * side / sampleRows
            context.fill(CGRect(x: 0, y: y, width: side, height: height))
            y += height
        }
        guard let image = context.makeImage() else { return nil }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? bytes as Data : nil
    }

    /// A colour with chroma enough to survive 8-bit quantization, inside the brightness gates.
    private static func vivid(_ random: inout SeededGenerator, hue: Double? = nil, brightness: ClosedRange<Double> = 0.3...0.9) -> AccentHSB {
        AccentHSB(hue: hue ?? Self.hue(&random), saturation: Double.random(in: 0.35...1, using: &random),
                  brightness: Double.random(in: brightness, using: &random))
    }

    private static func close(_ a: AccentHSB, _ b: AccentHSB) -> Bool {
        distance(a.hue, b.hue) < 0.02 && abs(a.saturation - b.saturation) < 0.02 && abs(a.brightness - b.brightness) < 0.02
    }

    @Test("a poster of one colour gives that colour made legible, drawn opaque or translucent, letterboxed or not; a grey one gives none")
    func oneColour() throws {
        var random = SeededGenerator(seed: 0x501D)
        for _ in 0..<Self.runs {
            let color = Self.vivid(&random, brightness: 0.8...0.9)
            let expected = try #require(ArtworkAccent.normalized(color))
            let alpha = Gen.pick([1, Double.random(in: 0.65...0.9, using: &random)], &random)
            let bar = Int.random(in: 0...5, using: &random)
            let black = Band(rows: bar, color: AccentHSB(hue: 0, saturation: 0, brightness: 0))
            let data = try #require(Self.png([black, Band(rows: Self.sampleRows - 2 * bar, color: color, alpha: alpha), black]))
            let accent = try #require(ArtworkAccent.accent(fromImageData: data), "\(color) alpha \(alpha) bars \(bar)")
            #expect(Self.close(accent, expected), "\(color) alpha \(alpha) bars \(bar): \(accent), not \(expected)")
            #expect(accent.hue >= 0 && accent.hue < 1, "\(accent)")

            let grey = AccentHSB(hue: 0, saturation: 0, brightness: Double.random(in: 0...1, using: &random))
            let greyData = try #require(Self.png([Band(rows: Self.sampleRows, color: grey)]))
            #expect(ArtworkAccent.accent(fromImageData: greyData) == nil)
        }
    }

    /// Area alone would answer "black" for most posters, and vividness alone once let a small
    /// red mark out-vote the muted blue seven-tenths a person would name.
    @Test("of two colours, the one covering more area times saturation wins; shadow, blown highlight, grey and a band mostly transparent never vote")
    func twoColours() throws {
        var random = SeededGenerator(seed: 0x7B0C)
        var contests = 0
        for _ in 0..<Self.runs {
            let rowsA = Int.random(in: 3...13, using: &random)
            let a = Band(rows: rowsA, color: Self.vivid(&random))
            let hueB = (a.color.hue + Double.random(in: 0.3...0.7, using: &random)).truncatingRemainder(dividingBy: 1)
            var b = Band(rows: Self.sampleRows - rowsA, color: Self.vivid(&random, hue: hueB))
            let votes: Bool
            switch Int.random(in: 0..<6, using: &random) {
            case 0: b.color.brightness = Double.random(in: 0.01...0.07, using: &random); votes = false
            case 1: b.color = AccentHSB(hue: hueB, saturation: 0.5, brightness: 0.99); votes = false
            case 2: b.color.saturation = 0; votes = false
            case 3: b.alpha = Double.random(in: 0.05...0.4, using: &random); votes = false
            default: votes = true
            }
            let scoreA = Double(a.rows) * a.color.saturation, scoreB = Double(b.rows) * b.color.saturation
            if votes {
                guard max(scoreA, scoreB) > 1.6 * min(scoreA, scoreB) else { continue }
                contests += 1
            }
            let winner = votes && scoreB > scoreA ? b.color : a.color
            let bands = Bool.random(using: &random) ? [a, b] : [b, a]
            let data = try #require(Self.png(bands))
            let accent = try #require(ArtworkAccent.accent(fromImageData: data))
            #expect(accent.hue >= 0 && accent.hue < 1, "\(accent)")
            #expect(Self.distance(accent.hue, winner.hue) < 0.03, "\(bands.map { ($0.rows, $0.color, $0.alpha) }) gave hue \(accent.hue)")
        }
        #expect(contests > Self.runs / 10, "\(contests) contests")
    }

    /// A truncated download or an HTML error page served with a 200 leaves the bar white.
    @Test("bytes that are not an image give no accent")
    func notAnImage() {
        var random = SeededGenerator(seed: 0xBAD)
        for _ in 0..<Self.runs {
            let noise = Data((0..<Int.random(in: 1...64, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) })
            let bytes = Gen.pick([Data(), Data([0]), Data("<html>404</html>".utf8), noise], &random)
            #expect(ArtworkAccent.accent(fromImageData: bytes) == nil, "\(bytes as NSData)")
        }
    }
}
