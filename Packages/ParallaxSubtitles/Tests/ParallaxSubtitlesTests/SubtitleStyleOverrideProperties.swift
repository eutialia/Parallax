import Foundation
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxSubtitles

/// Styles with any of their fields set, as Settings builds them and as a caller that wants one
/// change would.
@Suite("Style override fields", .timeLimit(.minutes(1)))
struct SubtitleStyleOverrideProperties {

    private static let cases = 500

    private static func style(_ random: inout SeededGenerator) -> SubtitleStyleOverride {
        func maybe<T>(_ value: T) -> T? { Bool.random(using: &random) ? value : nil }
        return SubtitleStyleOverride(
            fontFamily: maybe(SubtitleFontBundle.serifCueFamily),
            fontScale: maybe(Double.random(in: 0.5...2, using: &random)),
            primaryColor: maybe(SubtitleColor(red: 1, green: 1, blue: 0)),
            bold: maybe(Bool.random(using: &random)),
            opaqueBox: maybe(Bool.random(using: &random)),
            marginVertical: maybe(40),
            marginHorizontal: maybe(30)
        )
    }

    /// Each field set on its own.
    private static func singles(of style: SubtitleStyleOverride) -> [SubtitleStyleOverride] {
        [
            style.fontFamily.map { SubtitleStyleOverride(fontFamily: $0) },
            style.fontScale.map { SubtitleStyleOverride(fontScale: $0) },
            style.primaryColor.map { SubtitleStyleOverride(primaryColor: $0) },
            style.bold.map { SubtitleStyleOverride(bold: $0) },
            style.opaqueBox.map { SubtitleStyleOverride(opaqueBox: $0) },
            style.marginVertical.map { SubtitleStyleOverride(marginVertical: $0) },
            style.marginHorizontal.map { SubtitleStyleOverride(marginHorizontal: $0) },
        ].compactMap { $0 }
    }

    @Test("a style tells libass to replace what each of its fields asks for and nothing else, and a style with no field set changes nothing")
    func fieldsAddUp() {
        var random = SeededGenerator(seed: 0x6F_7672)
        for run in 0..<Self.cases {
            let style = Self.style(&random)

            let singles = Self.singles(of: style)

            let context = "run \(run): \(style)"
            #expect(style.overrideBits == singles.reduce(0) { $0 | $1.overrideBits }, "\(context)")
            #expect(singles.allSatisfy { $0.overrideBits != 0 }, "\(context)")
            #expect(style.isNoOp == (style.overrideBits == 0), "\(context)")
            #expect(style.isNoOp == singles.isEmpty, "\(context)")
        }
    }

    /// libass has one switch for all four colors, one for the border, ring and shadow, and one
    /// for the three margins: the box is painted in a color and drawn as a border.
    private static func switches(of style: SubtitleStyleOverride) -> Set<String> {
        var switches: Set<String> = []
        if style.fontFamily != nil { switches.insert("font") }
        if style.fontScale != nil { switches.insert("scale") }
        if style.bold != nil { switches.insert("weight") }
        if style.primaryColor != nil || style.opaqueBox != nil { switches.insert("colors") }
        if style.opaqueBox != nil { switches.insert("border") }
        if style.marginVertical != nil || style.marginHorizontal != nil { switches.insert("margins") }
        return switches
    }

    /// The second style differs from the first by one field, or trades fields that share a
    /// switch: the box for a color, one margin for the other.
    private static func neighbour(of style: SubtitleStyleOverride, _ random: inout SeededGenerator) -> SubtitleStyleOverride {
        var other = style
        switch Int.random(in: 0..<4, using: &random) {
        case 0:
            other.opaqueBox = style.opaqueBox == nil ? false : nil
        case 1:
            other.primaryColor = style.opaqueBox == nil ? nil : .black
            other.opaqueBox = style.opaqueBox == nil ? true : nil
        case 2:
            swap(&other.marginVertical, &other.marginHorizontal)
        default:
            other.bold = style.bold == nil ? true : nil
        }
        return other
    }

    @Test("two styles tell libass to replace the same things exactly when they set the same switches")
    func sameSwitchesSameBits() {
        var random = SeededGenerator(seed: 0x73_7774)
        for run in 0..<Self.cases {
            let style = Self.style(&random)
            let other = Bool.random(using: &random) ? Self.neighbour(of: style, &random) : Self.style(&random)

            #expect((style.overrideBits == other.overrideBits) == (Self.switches(of: style) == Self.switches(of: other)), "run \(run): \(style) against \(other)")
        }
    }
}
