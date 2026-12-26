import CoreText
import Foundation

/// A face in a font file as CoreText reads it, to hold the package's own reading against.
struct ShippedFace {
    let fileName: String
    let font: CTFont

    /// The name libass matches a font by. CoreText's family name puts a SemiBold under the Regular's.
    var familyName: String { (CTFontCopyFullName(font) as String).replacing(" Regular", with: "") }

    var emBox: Double {
        let os2 = CTFontCopyTable(font, CTFontTableTag(kCTFontTableOS2), [])! as Data
        let winAscentAndDescent = (0..<2).map { Double(os2[74 + 2 * $0]) * 256 + Double(os2[75 + 2 * $0]) }
        return winAscentAndDescent.reduce(0, +) / Double(CTFontGetUnitsPerEm(font))
    }

    func covers(_ scalar: Unicode.Scalar) -> Bool {
        let units = Array(String(scalar).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
    }

    static func faces(of url: URL) -> [ShippedFace] {
        (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as! [CTFontDescriptor]).map {
            ShippedFace(fileName: url.lastPathComponent, font: CTFontCreateWithFontDescriptor($0, 0, nil))
        }
    }
}
