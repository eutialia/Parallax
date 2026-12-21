import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Parallax

@Suite("BlurHash decoding")
struct BlurHashProperties {
    private static let referenceHashes = [
        "LEHLh[WB2yk8pyoJadR*.7kCMdnj",
        "LGF5]+Yk^6#M@-5c,1J5@[or[Q6.",
        "L6Pj0^jE.AyE_3t7t7R**0o#DgR4",
        "LKO2?U%2Tw=w]~RBVZRi};RPxuwH",
        "000000", // 1×1 black DC-only minimum length
        "00~~~~", // 1×1 bright white DC-only
    ]

    private static let malformedHashes = [
        "",
        "short",
        "LEHLh[WB2yk8pyoJadR*.7kCMdn",   // 1 byte short
        "LEHLh[WB2yk8pyoJadR*.7kCMdnjX", // 1 byte long
        "LEHLh[WB2yk8pyoJadR*.7kCMdn ",  // space outside base83 alphabet
        "LEHLh[WB2yk8pyoJadR*.7kCMdé",   // 28 UTF-8 bytes (passes length check), non-ASCII bytes
        "~" + String(repeating: "0", count: 43), // 44 bytes = 4 + 2*2*10 (passes length check), numY = 10 out of 1...9
    ]

    @Test("separable LUT decode matches the naive reference cosine sum within 1 LSB per channel")
    func matchesNaiveReference() throws {
        let sizes = [(21, 32), (32, 18), (16, 16), (1, 1)]
        for hash in Self.referenceHashes {
            for (width, height) in sizes {
                let image = try #require(BlurHashDecoder.cgImage(from: hash, width: width, height: height))
                #expect(image.width == width)
                #expect(image.height == height)
                let actual = try #require(image.dataProvider?.data as Data?)
                let expected = try #require(naivePixels(hash: hash, width: width, height: height))
                #expect(actual.count == expected.count)
                for index in 0..<actual.count {
                    let diff = abs(Int(actual[index]) - Int(expected[index]))
                    #expect(diff <= 1, "hash=\(hash) \(width)x\(height) byte \(index): got \(actual[index]) expected \(expected[index])")
                }
            }
        }
    }

    @Test("malformed hashes return nil instead of trapping")
    func rejectsMalformedInput() {
        for bad in Self.malformedHashes {
            #expect(BlurHashDecoder.cgImage(from: bad, width: 16, height: 16) == nil, "accepted \(bad)")
            #expect(BlurHashDecoder.meshField(from: bad) == nil, "mesh accepted \(bad)")
        }
    }

    @Test("mesh field sampling matches the naive cosine field in RGB and folds per-row alphas")
    func meshFieldMatchesNaiveRGBAndAlphas() throws {
        let hash = Self.referenceHashes[0]
        let field = try #require(BlurHashDecoder.meshField(from: hash))
        let columns = 5
        let rows = 5
        let yStart: Float = 1.0
        let yEnd: Float = 0.6
        let offsets: [Float] = [0.05, -0.11, 0.17, -0.22, 0.25]
        let alphas: [Double] = [0.7, 0.392, 0.175, 0.042, 0.0]

        let colors = field.colors(
            columns: columns, rows: rows,
            yStart: yStart, yEnd: yEnd,
            rowXOffsets: offsets,
            rowAlphas: alphas
        )
        let expected = try #require(naiveMeshColors(
            hash: hash, columns: columns, rows: rows,
            yStart: yStart, yEnd: yEnd, rowXOffsets: offsets, rowAlphas: alphas
        ))
        #expect(colors.count == expected.count)
        for index in 0..<colors.count {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            #expect(UIColor(colors[index]).getRed(&r, green: &g, blue: &b, alpha: &a))
            let exp = expected[index]
            #expect(abs(Double(r) - exp.0) < 1e-3, "vertex \(index) red mismatch")
            #expect(abs(Double(g) - exp.1) < 1e-3, "vertex \(index) green mismatch")
            #expect(abs(Double(b) - exp.2) < 1e-3, "vertex \(index) blue mismatch")
            #expect(abs(Double(a) - exp.3) < 1e-3, "vertex \(index) alpha mismatch")
        }
    }

    // Naive O(W*H*numX*numY) reference decoder for differential verification.
    private func naiveComponents(hash: String) -> (Int, Int, [(Float, Float, Float)])? {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~")
        let chars = Array(hash)
        func dec83(_ from: Int, _ to: Int) -> Int? {
            var v = 0
            for i in from..<to {
                guard let d = alphabet.firstIndex(of: chars[i]) else { return nil }
                v = v * 83 + d
            }
            return v
        }
        func sRGBToLinear(_ v: Int) -> Float {
            let f = Float(v) / 255
            return f <= 0.04045 ? f / 12.92 : pow((f + 0.055) / 1.055, 2.4)
        }
        guard chars.count >= 6, let sizeFlag = dec83(0, 1) else { return nil }
        let numY = sizeFlag / 9 + 1
        let numX = sizeFlag % 9 + 1
        guard chars.count == 4 + 2 * numX * numY, let qMax = dec83(1, 2) else { return nil }
        let maxVal = Float(qMax + 1) / 166
        var colours: [(Float, Float, Float)] = []
        for i in 0..<(numX * numY) {
            if i == 0 {
                guard let v = dec83(2, 6) else { return nil }
                colours.append((sRGBToLinear(v >> 16), sRGBToLinear((v >> 8) & 255), sRGBToLinear(v & 255)))
            } else {
                guard let v = dec83(4 + i * 2, 6 + i * 2) else { return nil }
                let r = v / (19 * 19), g = (v / 19) % 19, b = v % 19
                colours.append((
                    copysign(pow(abs((Float(r) - 9) / 9), 2), Float(r) - 9) * maxVal,
                    copysign(pow(abs((Float(g) - 9) / 9), 2), Float(g) - 9) * maxVal,
                    copysign(pow(abs((Float(b) - 9) / 9), 2), Float(b) - 9) * maxVal
                ))
            }
        }
        return (numX, numY, colours)
    }

    private func naiveLinearToSRGBFloat(_ v: Float) -> Float {
        let c = max(0, min(1, v))
        return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    private func naivePixels(hash: String, width: Int, height: Int) -> Data? {
        guard let (numX, numY, colours) = naiveComponents(hash: hash) else { return nil }
        var out = Data(count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                var r: Float = 0, g: Float = 0, b: Float = 0
                for j in 0..<numY {
                    for i in 0..<numX {
                        let basis = cos(Float.pi * Float(x) * Float(i) / Float(width))
                            * cos(Float.pi * Float(y) * Float(j) / Float(height))
                        let c = colours[i + j * numX]
                        r += c.0 * basis; g += c.1 * basis; b += c.2 * basis
                    }
                }
                let o = (y * width + x) * 4
                out[o] = UInt8((naiveLinearToSRGBFloat(r) * 255).rounded())
                out[o + 1] = UInt8((naiveLinearToSRGBFloat(g) * 255).rounded())
                out[o + 2] = UInt8((naiveLinearToSRGBFloat(b) * 255).rounded())
                out[o + 3] = 255
            }
        }
        return out
    }

    private func naiveMeshColors(
        hash: String, columns: Int, rows: Int,
        yStart: Float, yEnd: Float,
        rowXOffsets: [Float], rowAlphas: [Double]
    ) -> [(Double, Double, Double, Double)]? {
        guard let (numX, numY, colours) = naiveComponents(hash: hash) else { return nil }
        var out: [(Double, Double, Double, Double)] = []
        for row in 0..<rows {
            let y = yStart + (yEnd - yStart) * (Float(row) / Float(rows - 1))
            for col in 0..<columns {
                let x = Float(col) / Float(columns - 1) + rowXOffsets[row]
                var r: Float = 0, g: Float = 0, b: Float = 0
                for j in 0..<numY {
                    for i in 0..<numX {
                        let basis = cos(Float.pi * x * Float(i)) * cos(Float.pi * y * Float(j))
                        let c = colours[i + j * numX]
                        r += c.0 * basis; g += c.1 * basis; b += c.2 * basis
                    }
                }
                out.append((
                    Double(naiveLinearToSRGBFloat(r)),
                    Double(naiveLinearToSRGBFloat(g)),
                    Double(naiveLinearToSRGBFloat(b)),
                    rowAlphas[row]
                ))
            }
        }
        return out
    }
}
