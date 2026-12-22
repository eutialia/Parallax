import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import Parallax

@Suite("TileFooterBlur properties")
struct TileFooterBlurProperties {
    @Test("rampAlpha is monotonic from 0 to 1 and matches the 5-stop blur ramp")
    func rampAlphaMatchesStops() {
        #expect(TileFooterBlur.rampAlpha(at: -0.1) == 0)
        #expect(TileFooterBlur.rampAlpha(at: 0.0) == 0)
        #expect(abs(TileFooterBlur.rampAlpha(at: 0.35) - 0.15) < 0.0001)
        #expect(abs(TileFooterBlur.rampAlpha(at: 0.60) - 0.55) < 0.0001)
        #expect(abs(TileFooterBlur.rampAlpha(at: 0.82) - 0.90) < 0.0001)
        #expect(TileFooterBlur.rampAlpha(at: 1.0) == 1.0)
        #expect(TileFooterBlur.rampAlpha(at: 1.5) == 1.0)

        var prev = -1.0
        for step in 0...100 {
            let value = TileFooterBlur.rampAlpha(at: Double(step) / 100.0)
            #expect(value >= prev)
            prev = value
        }
    }

    @Test("process preserves dimensions, blurs and frost-tints the bottom band only, and fails open on non-upright or tiny images")
    func processBlursAndTintsBottomBand() throws {
        // High-contrast checkerboard so blur softens contrast while leaving rows above the band untouched.
        let width = 80
        let height = 120
        var raw = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let isLight = ((x / 4) + (y / 4)) % 2 == 0
                let v: UInt8 = isLight ? 240 : 20
                let o = (y * width + x) * 4
                raw[o] = v; raw[o + 1] = v; raw[o + 2] = v; raw[o + 3] = 255
            }
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let inputProvider = try #require(CGDataProvider(data: Data(raw) as CFData))
        let inputCG = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: inputProvider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let input = UIImage(cgImage: inputCG, scale: 2, orientation: .up)

        let processor = TileFooterBlur(preset: .captioned)
        let out = try #require(processor.process(input))
        let outCG = try #require(out.cgImage)
        #expect(outCG.width == width)
        #expect(outCG.height == height)
        #expect(out.scale == 2)

        let outBytes = try #require(outCG.dataProvider?.data as Data?)
        // Row at 50% height (above the 34% bottom band) must remain untouched.
        let midRowOffset = (height / 2) * width * 4
        for x in 0..<width {
            let o = midRowOffset + x * 4
            #expect(outBytes[o] == raw[o])
            #expect(outBytes[o + 1] == raw[o + 1])
            #expect(outBytes[o + 2] == raw[o + 2])
        }
        // Row inside the upper half of the 34% band (at ~80% down) must already be modified.
        let upperBandRow = Int(Double(height) * 0.80)
        var upperDiffCount = 0
        for x in 0..<width {
            let o = (upperBandRow * width + x) * 4
            if outBytes[o] != raw[o] { upperDiffCount += 1 }
        }
        #expect(upperDiffCount > width / 2, "Expected blur band to start well above 80% height")

        // Bottom row (y = height - 1) must have much lower contrast AND darker mean (frost tint) than 130.
        let bottomRowOffset = (height - 1) * width * 4
        var minVal: UInt8 = 255
        var maxVal: UInt8 = 0
        var sum = 0
        for x in 0..<width {
            let b = outBytes[bottomRowOffset + x * 4]
            minVal = min(minVal, b)
            maxVal = max(maxVal, b)
            sum += Int(b)
        }
        #expect(Int(maxVal) - Int(minVal) < 80, "Expected blurred bottom row, got contrast \(Int(maxVal) - Int(minVal))")
        let bottomMean = Double(sum) / Double(width)
        #expect(bottomMean < 118, "Expected dark-frost tint to lower bottom row mean below 118, got \(bottomMean)")

        // Non-upright EXIF orientation fails open without mutating pixels.
        let rotated = UIImage(cgImage: inputCG, scale: 1, orientation: .right)
        let rotatedOut = try #require(processor.process(rotated))
        #expect(rotatedOut === rotated)

        // Tiny image fails open cleanly.
        let tinyProvider = try #require(CGDataProvider(data: Data(repeating: 128, count: 16) as CFData))
        let tinyCG = try #require(CGImage(
            width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 8, space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: tinyProvider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let tiny = UIImage(cgImage: tinyCG)
        let tinyOut = try #require(processor.process(tiny))
        #expect(tinyOut.cgImage?.width == 2 && tinyOut.cgImage?.height == 2)
    }
}
