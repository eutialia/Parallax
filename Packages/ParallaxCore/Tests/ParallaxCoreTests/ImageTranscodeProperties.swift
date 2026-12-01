import CoreGraphics
import Foundation
import ImageIO
import ParallaxCore
import ParallaxCoreTestSupport
import Testing
import UniformTypeIdentifiers

/// Its inputs are PNG bytes from the software encoder, so a decode never goes through the encoder
/// under test, and the cases run on any host.
@Suite("How artwork is shrunk to a tile and stored")
struct ImageTranscodeProperties {
    /// The long edge lands on the ceiling, never past it and never by upscaling; landing exactly on
    /// it proves the thumbnail came from the full image, not an embedded one a poster lacks.
    @Test("a decoded tile's long edge is the ceiling or the source's, whichever is smaller, at the source's aspect")
    func downscale() throws {
        var random = SeededGenerator(seed: 0xD05C)
        let sizes = [(1, 1), (1, 300), (300, 1), (640, 360), (360, 640), (512, 512)]
            + (0..<30).map { _ in (Int.random(in: 1...900, using: &random), Int.random(in: 1...900, using: &random)) }
        for (width, height) in sizes {
            let source = try #require(makeTestImage(width: width, height: height))
            let data = try #require(Bool.random(using: &random) ? pngData(for: source) : Self.jpegWithThumbnail(source))
            let longEdge = max(width, height)
            let ceiling = Gen.pick([-10, 0, 1, longEdge - 1, longEdge, longEdge + 1, 4096, Int.random(in: 2...900, using: &random)], &random)
            let tile = try #require(ImageTranscode.downscaledImage(from: data, maxPixelSize: ceiling), "\(width)×\(height) at \(ceiling)")
            #expect(max(tile.width, tile.height) == min(max(1, ceiling), longEdge), "\(width)×\(height) at \(ceiling)")
            let scale = Double(max(tile.width, tile.height)) / Double(longEdge)
            #expect(abs(Double(tile.width) - Double(width) * scale) <= 1 && abs(Double(tile.height) - Double(height) * scale) <= 1,
                    "\(width)×\(height) at \(ceiling) gave \(tile.width)×\(tile.height)")
        }
    }

    /// A server that answers artwork with an error page or a cut-off file gets a placeholder,
    /// not a bogus image.
    @Test("bytes that are not a whole image decode to nothing")
    func garbageIsRejected() throws {
        var random = SeededGenerator(seed: 0x6A2B)
        let image = try #require(makeTestImage(width: 64, height: 48))
        let png = try #require(pngData(for: image))
        var inputs = [Data(), Data("not an image".utf8), Data([0xFF, 0xD8, 0x00]), Data("<html>404</html>".utf8)]
        inputs += (0..<20).map { _ in Data((0..<Int.random(in: 1...512, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) }) }
        inputs += [8, 16, 33].map { png.prefix($0) }
        for data in inputs {
            #expect(ImageTranscode.downscaledImage(from: data, maxPixelSize: 128) == nil, "\(data.count) bytes")
        }
    }

    /// Never PNG, whose lossless coder bloats a video frame five to ten times.
    @Test("an encoded still is HEIC, or JPEG where the host has no HEVC encoder, and decodes back at its own size")
    func encodeRoundTrips() async throws {
        var random = SeededGenerator(seed: 0xE2C0)
        for _ in 0..<8 {
            let width = Int.random(in: 1...400, using: &random), height = Int.random(in: 1...400, using: &random)
            let image = try #require(makeTestImage(width: width, height: height))
            let data = try await ImageTranscode.encodeHEIC(image, quality: Double.random(in: 0...1, using: &random))
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let type = try #require(CGImageSourceGetType(source) as String?)
            #expect(type == UTType.heic.identifier || type == UTType.jpeg.identifier, "\(type)")
            let bounds = try #require(decodedPixelBounds(data))
            #expect(bounds.width == width && bounds.height == height, "\(width)×\(height)")
        }
    }

    /// The default 0.75 is a knee; a lower setting has to buy smaller tiles. A gradient, because a
    /// flat fill compresses to the same bytes at every quality.
    @Test("a lower quality never takes more bytes")
    func qualityShrinksTheBytes() async throws {
        let image = try #require(Self.gradient(width: 320, height: 320))
        var sizes: [Int] = []
        for quality in [0.05, 0.3, 0.6, 0.95] {
            sizes.append(try await ImageTranscode.encodeHEIC(image, quality: quality).count)
        }
        #expect(sizes == sizes.sorted() && sizes.first! < sizes.last!, "\(sizes)")
    }

    /// A camera-style JPEG that carries its own small preview, which a tile must not settle for.
    private static func jpegWithThumbnail(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationEmbedThumbnail: true, kCGImageDestinationLossyCompressionQuality: 0.9]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func gradient(width: Int, height: Int) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        for x in stride(from: 0, to: width, by: 2) {
            for y in stride(from: 0, to: height, by: 2) {
                let value = Double((x &* 7 &+ y &* 13) % 255) / 255
                context.setFillColor(CGColor(red: value, green: 1 - value, blue: value * 0.5, alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 2, height: 2))
            }
        }
        return context.makeImage()
    }
}
