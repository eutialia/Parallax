import Accelerate
import CoreGraphics
import Nuke
import ParallaxFeatures
import UIKit

/// Bakes a progressive bottom-edge frost blur into static shelf poster bitmaps once off the main
/// thread (cached in Nuke's memory + disk cache), replacing the live per-tile `CABackdropLayer`
/// (`.ultraThinMaterial`) + `.mask(LinearGradient)` offscreen passes on shelf tiles.
///
/// `MediaThumbnail` still draws the dynamic `LinearGradient` darkening scrim, caption, and progress
/// bar on top so Dynamic Type and progress updates stay crisp.
struct TileFooterBlur: ImageProcessing, Hashable, Sendable {
    enum Preset: String, Hashable, Sendable {
        /// Poster or landscape tile carrying a footer caption (with optional progress bar).
        case captioned
        /// Tile carrying a progress bar without a caption.
        case barOnly

        /// Fraction of the bitmap height covered by the progressive blur band, aligned with the
        /// measured footer heights on Home and Series shelves.
        var heightFraction: Double {
            switch self {
            case .captioned: 0.34
            case .barOnly: 0.27
            }
        }
    }

    let preset: Preset

    /// Fail-open ceiling matching `LogoAlphaTrim`.
    private static let maxDimension = 4096

    var identifier: String { "parallax.tile-footer-blur.v2.\(preset.rawValue)" }

    func process(_ image: PlatformImage) -> PlatformImage? {
        // Fail open on non-upright orientations so EXIF-rotated assets never blur the wrong edge.
        guard image.imageOrientation == .up, let cg = image.cgImage else { return image }
        let width = cg.width
        let height = cg.height
        guard width > 4, height > 8,
              width <= Self.maxDimension, height <= Self.maxDimension else {
            return image
        }

        let bytesPerRow = width * 4
        let totalBytes = bytesPerRow * height
        guard let mutableData = NSMutableData(length: totalBytes) else { return image }
        let pixelBase = mutableData.mutableBytes.assumingMemoryBound(to: UInt8.self)
        // Preserve Display P3 / wide-color RGB spaces instead of clipping to sRGB.
        let colorSpace: CGColorSpace = if let src = cg.colorSpace, src.model == .rgb {
            src
        } else {
            CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }

        guard let ctx = CGContext(
            data: pixelBase,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return image }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Blur only the bottom strip covered by the footer ramp (plus a kernel-sized overlap above
        // it so the top edge of the kernel samples real poster pixels instead of repeating row 0).
        let bandHeight = max(8, min(height, Int((Double(height) * preset.heightFraction).rounded())))
        let bandTop = height - bandHeight
        let rawKernel = max(9, min(51, Int((Double(height) / 14.0).rounded())))
        let kernelSize = UInt32(rawKernel | 1) // vImageBoxConvolve requires an odd kernel size
        let padTop = min(bandTop, Int(kernelSize))
        let workTop = bandTop - padTop
        let workHeight = height - workTop
        let workOffset = workTop * bytesPerRow
        let workBytes = workHeight * bytesPerRow

        var srcStrip = [UInt8](repeating: 0, count: workBytes)
        srcStrip.withUnsafeMutableBytes { dst in
            if let dstBase = dst.baseAddress {
                memcpy(dstBase, pixelBase.advanced(by: workOffset), workBytes)
            }
        }
        var tmpStrip = [UInt8](repeating: 0, count: workBytes)

        // Three box-convolve passes approximate a smooth Gaussian blur on the bottom strip.
        let convolved: Bool = srcStrip.withUnsafeMutableBytes { bufA in
            tmpStrip.withUnsafeMutableBytes { bufB in
                guard let ptrA = bufA.baseAddress, let ptrB = bufB.baseAddress else { return false }
                var vA = vImage_Buffer(
                    data: ptrA,
                    height: vImagePixelCount(workHeight),
                    width: vImagePixelCount(width),
                    rowBytes: bytesPerRow
                )
                var vB = vImage_Buffer(
                    data: ptrB,
                    height: vImagePixelCount(workHeight),
                    width: vImagePixelCount(width),
                    rowBytes: bytesPerRow
                )
                let flags = vImage_Flags(kvImageEdgeExtend)
                let e1 = vImageBoxConvolve_ARGB8888(&vA, &vB, nil, 0, 0, kernelSize, kernelSize, nil, flags)
                guard e1 == kvImageNoError else { return false }
                let e2 = vImageBoxConvolve_ARGB8888(&vB, &vA, nil, 0, 0, kernelSize, kernelSize, nil, flags)
                guard e2 == kvImageNoError else { return false }
                let e3 = vImageBoxConvolve_ARGB8888(&vA, &vB, nil, 0, 0, kernelSize, kernelSize, nil, flags)
                return e3 == kvImageNoError
            }
        }
        guard convolved else { return image }

        // Progressive blend over the bottom `bandHeight` rows using the 5-stop ramp from
        // `shelfTileFooterBlurRampMask`, plus a subtle dark-frost tint.
        // Byte order is BGRA (byteOrder32Little + noneSkipFirst -> [B, G, R, X]).
        let tintB = 26
        let tintG = 24
        let tintR = 24
        let frostMix = 56 // ~22% dark frost tint at full mask opacity (56 / 255)

        tmpStrip.withUnsafeBufferPointer { blurBuf in
            let denom = Double(max(1, bandHeight - 1))
            for y in 0..<bandHeight {
                let t = Double(y) / denom
                let maskAlpha = Int((Self.rampAlpha(at: t) * 255.0).rounded())
                if maskAlpha <= 0 { continue }
                let invMask = 255 - maskAlpha
                let dstRow = (bandTop + y) * bytesPerRow
                let blurRow = (padTop + y) * bytesPerRow

                for x in 0..<width {
                    let dIdx = dstRow + x * 4
                    let bIdx = blurRow + x * 4
                    let bb = (Int(blurBuf[bIdx]) * (255 - frostMix) + tintB * frostMix) / 255
                    let bg = (Int(blurBuf[bIdx + 1]) * (255 - frostMix) + tintG * frostMix) / 255
                    let br = (Int(blurBuf[bIdx + 2]) * (255 - frostMix) + tintR * frostMix) / 255

                    pixelBase[dIdx] = UInt8((bb * maskAlpha + Int(pixelBase[dIdx]) * invMask) / 255)
                    pixelBase[dIdx + 1] = UInt8((bg * maskAlpha + Int(pixelBase[dIdx + 1]) * invMask) / 255)
                    pixelBase[dIdx + 2] = UInt8((br * maskAlpha + Int(pixelBase[dIdx + 2]) * invMask) / 255)
                    pixelBase[dIdx + 3] = 255
                }
            }
        }

        // `mutableData` is never mutated again after this point, so handing it straight to
        // `CGDataProvider` avoids a second full-image copy.
        guard let provider = CGDataProvider(data: mutableData as CFData),
              let outCG = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(
                      rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                  ),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return image
        }
        return UIImage(cgImage: outCG, scale: image.scale, orientation: image.imageOrientation)
    }

    /// 5-stop piecewise linear ramp matching `shelfTileFooterBlurRampMask`:
    /// `(0.0, 0.0), (0.35, 0.15), (0.60, 0.55), (0.82, 0.90), (1.0, 1.0)`.
    static func rampAlpha(at t: Double) -> Double {
        if t <= 0 { return 0 }
        if t < 0.35 { return (t / 0.35) * 0.15 }
        if t < 0.60 { return 0.15 + ((t - 0.35) / 0.25) * 0.40 }
        if t < 0.82 { return 0.55 + ((t - 0.60) / 0.22) * 0.35 }
        if t < 1.0 { return 0.90 + ((t - 0.82) / 0.18) * 0.10 }
        return 1.0
    }
}

extension TileText.Footer {
    /// Single source of truth for the `TileFooterBlur` preset shared by `MediaThumbnail` and
    /// `HomeView`'s shelf prefetcher so display and prefetch always hit the same cache key.
    var bakedBlurPreset: TileFooterBlur.Preset {
        caption == nil ? .barOnly : .captioned
    }
}
