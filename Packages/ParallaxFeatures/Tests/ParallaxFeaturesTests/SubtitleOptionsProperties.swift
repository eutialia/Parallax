import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import ParallaxPlayback
import Testing

/// What picking an option in the Subtitles menu does, over generated saved styles.
@Suite("Subtitle options")
struct SubtitleOptionsProperties {
    private static let styles: [SubtitleStyle] = {
        var random = SeededGenerator(seed: 0x5B71)
        let channel = { (random: inout SeededGenerator) in [0, 0.3, 0.45, 0.92, 1].randomElement(using: &random)! }
        return (0..<80).map { _ in
            SubtitleStyle(
                foreground: Bool.random(using: &random)
                    ? SubtitleOptions.colors.randomElement(using: &random)!.rgba
                    : .init(red: channel(&random), green: channel(&random), blue: channel(&random),
                            alpha: [1, 0.9, 0.5].randomElement(using: &random)!),
                fontScale: (SubtitleOptions.sizes + [0.6, 1.0004, 3]).randomElement(using: &random)!,
                fontDesign: SubtitleFontDesign.allCases.randomElement(using: &random)!,
                background: [SubtitleBackground.outline, .opaqueBox].randomElement(using: &random)!,
                verticalOffsetRatio: (SubtitleOptions.positions.map(\.ratio) + [0.03, 0.5]).randomElement(using: &random)!
            )
        }
    }()

    @Test("Each list marks at most one option, and picking one marks it alone in its list and leaves every other list as it was",
          arguments: styles)
    func pickingMarksOneAndKeepsTheRest(_ style: SubtitleStyle) {
        let groups = SubtitleOptions.groups(for: style)
        #expect(groups.allSatisfy { $0.options.filter(\.isSelected).count <= 1 })
        // The iPhone picker finds the picked option by it.
        #expect(groups.allSatisfy { Set($0.options.map(\.id)).count == $0.options.count })
        for (index, group) in groups.enumerated() {
            for option in group.options {
                let after = SubtitleOptions.groups(for: option.picks)
                #expect(after[index].options.filter(\.isSelected).map(\.title) == [option.title])
                for other in groups.indices where other != index {
                    #expect(after[other].options.map(\.isSelected) == groups[other].options.map(\.isSelected))
                }
            }
        }
    }
}
