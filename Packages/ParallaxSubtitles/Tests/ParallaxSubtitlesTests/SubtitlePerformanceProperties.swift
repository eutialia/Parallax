import CSubtitleBlend
import Foundation
import Libass
@testable import ParallaxSubtitles
import Testing

@Suite("Subtitle performance properties")
struct SubtitlePerformanceProperties {
    @Test("Lazy per-file SFNT metrics and cmap coverage agree with full face parsing for every routed family and stay order-independent")
    func lazyFontParsingMatchesFullParse() throws {
        // Unlisted sibling faces inside pan-CJK TTCs must deterministically return nil/false
        // both before and after any routed CJK family loads.
        #expect(SubtitleFontBundle.metrics(forFamily: "Noto Sans CJK HK") == nil)
        #expect(!SubtitleFontBundle.covers(0x4E2D, family: "Noto Sans CJK HK"))

        let allFaces = SubtitleFontBundle.fileURLs.flatMap(SFNTFace.faces(of:))
        let byName = Dictionary(uniqueKeysWithValues: allFaces.map { ($0.familyName, $0) })
        let routedFamilies = SubtitleFontBundle.fileNameByFamily.keys.sorted()
        #expect(!routedFamilies.isEmpty)

        // Check metrics for every routed family, plus unknown family returning nil.
        for family in routedFamilies {
            let full = try #require(byName[family], "Missing shipped face for \(family)")
            let lazyMetrics = SubtitleFontBundle.metrics(forFamily: family)
            #expect(lazyMetrics == full.metrics, "Metrics mismatch for \(family)")
        }
        #expect(SubtitleFontBundle.metrics(forFamily: "Nonexistent Font Family") == nil)
        #expect(SubtitleFontBundle.metrics(forFamily: "Noto Sans CJK HK") == nil)

        // Check cmap coverage across Latin, Serif Cue, Arabic, Thai, and all 4 CJK regions (JP/KR/SC/TC).
        let sampleScalars: [UInt32] = [0x0041, 0x00E9, 0x0416, 0x0627, 0x0E01, 0x4E2D, 0x3042, 0xAC00, 0x266A]
        let sampleFamilies = [
            SubtitleFontBundle.sansFamily,
            SubtitleFontBundle.serifCueFamily,
            "Noto Naskh Arabic",
            "Noto Sans Thai",
            "Noto Sans CJK JP",
            "Noto Sans CJK KR",
            "Noto Sans CJK SC",
            "Noto Sans CJK TC",
        ]
        for family in sampleFamilies {
            let full = try #require(byName[family])
            for scalar in sampleScalars {
                #expect(
                    SubtitleFontBundle.covers(scalar, family: family) == full.coverage.contains(scalar),
                    "Coverage mismatch for \(family) U+\(String(scalar, radix: 16))"
                )
            }
        }
        #expect(!SubtitleFontBundle.covers(0x0041, family: "Nonexistent Font Family"))
        #expect(!SubtitleFontBundle.covers(0x4E2D, family: "Noto Sans CJK HK"))
    }

    @Test("ASSScriptBuilder.timecode matches zero-padded H:MM:SS.cc formatting across edge and sampled values")
    func timecodeFormattingParity() {
        let samples: [Double] = [
            -10, 0, 0.004, 0.005, 0.099, 0.999, 1.0, 9.05, 59.994, 59.996,
            60.0, 3599.99, 3600.0, 3661.25, 359_999.99, 500_000.0,
        ]
        for seconds in samples {
            let clamped = min(max(0, seconds), 359_999.99)
            let total = Int((clamped * 100).rounded())
            let cs = total % 100
            let totalSeconds = total / 100
            let s = totalSeconds % 60
            let m = (totalSeconds / 60) % 60
            let h = totalSeconds / 3600
            let reference = String(format: "%d:%02d:%02d.%02d", h, m, s, cs)
            #expect(ASSScriptBuilder.timecode(seconds) == reference, "Mismatch at \(seconds)")
        }
    }

    @Test("subtitle_blend_images opaque, empty-dst, and layered fast paths match exact integer source-over compositing")
    func blendFastPathsMatchReference() throws {
        // Two overlapping 4x2 layers: layer 1 has opaque + semi-transparent + transparent pixels;
        // layer 2 composites semi-transparent and opaque pixels on top.
        var bmp1: [UInt8] = [
            0, 128, 255, 64,
            255, 200, 0, 255,
        ]
        var bmp2: [UInt8] = [
            255, 128, 128, 0,
            64, 255, 180, 128,
        ]
        // Packed RGBA where A is transparency (0 = opaque, 0xFF = transparent).
        let color1: UInt32 = (220 << 24) | (100 << 16) | (50 << 8) | 0x00   // opacity = 255
        let color2: UInt32 = (40 << 24) | (180 << 16) | (240 << 8) | 0x40   // opacity = 191

        let actual: [UInt8] = try bmp1.withUnsafeMutableBufferPointer { p1 in
            try bmp2.withUnsafeMutableBufferPointer { p2 in
                var img2 = ASS_Image(
                    w: 4, h: 2, stride: 4, bitmap: p2.baseAddress,
                    color: color2, dst_x: 10, dst_y: 20, next: nil, type: IMAGE_TYPE_CHARACTER
                )
                return try withUnsafeMutablePointer(to: &img2) { nextPtr in
                    var img1 = ASS_Image(
                        w: 4, h: 2, stride: 4, bitmap: p1.baseAddress,
                        color: color1, dst_x: 10, dst_y: 20, next: nextPtr, type: IMAGE_TYPE_CHARACTER
                    )
                    let result = subtitle_blend_images(&img1)
                    defer { if let pixels = result.pixels { free(pixels) } }
                    #expect(!result.is_empty)
                    #expect(result.width == 4 && result.height == 2)
                    let pixels = try #require(result.pixels)
                    return Array(UnsafeBufferPointer(start: pixels, count: result.byte_count))
                }
            }
        }

        // Compute exact naive integer reference (no fast paths).
        func div255(_ v: UInt32) -> UInt32 { (v + 1 + (v >> 8)) >> 8 }
        func clamp(_ v: UInt32) -> UInt8 { v > 255 ? 255 : UInt8(v) }
        var expected = [UInt8](repeating: 0, count: 4 * 2 * 4)
        for (bmp, color) in [(bmp1, color1), (bmp2, color2)] {
            let opacity = 255 - (color & 0xFF)
            let sr = (color >> 24) & 0xFF
            let sg = (color >> 16) & 0xFF
            let sb = (color >> 8) & 0xFF
            for i in 0..<8 {
                let cov = UInt32(bmp[i])
                if cov == 0 { continue }
                let a = div255(cov * opacity)
                if a == 0 { continue }
                let inv = 255 - a
                let o = i * 4
                expected[o + 0] = clamp(div255(sb * a) + div255(UInt32(expected[o + 0]) * inv))
                expected[o + 1] = clamp(div255(sg * a) + div255(UInt32(expected[o + 1]) * inv))
                expected[o + 2] = clamp(div255(sr * a) + div255(UInt32(expected[o + 2]) * inv))
                expected[o + 3] = clamp(a + div255(UInt32(expected[o + 3]) * inv))
            }
        }
        #expect(actual == expected)
    }
}
