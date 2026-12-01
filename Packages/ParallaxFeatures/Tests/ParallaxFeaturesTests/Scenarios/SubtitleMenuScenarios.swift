import Foundation
import ParallaxFeatures
import ParallaxPlayback
import Testing

/// What the Subtitles menu lists and marks, read from the preferences it binds to.
@MainActor
@Suite("Subtitles menu", .timeLimit(.minutes(1)))
struct SubtitleMenuScenarios {
    @Test("A fresh install's menu lists every option with the default marked in each list, and a pick is marked and kept across a relaunch")
    func menuMarksTheDefaultsThenAPick() async throws {
        let world = try await AppWorld.launch()
        let prefs = world.app.subtitlePreferences

        #expect(prefs.optionGroups.map(\.title) == ["Size", "Color", "Font", "Background", "Position"])
        #expect(prefs.optionGroups.map(\.caption) == [
            "Plain subtitles render at this size in every video and orientation.",
            "The fill color for plain subtitles.",
            "The typeface for plain subtitles.",
            "The outline or box that keeps plain subtitles readable.",
            "Raises plain subtitles from the bottom of the screen.",
        ])
        #expect(prefs.optionGroups[0].options.map(\.title) == ["50%", "75%", "100% (Default)", "125%", "150%", "175%", "200%"])
        #expect(Self.marked(prefs) == ["100% (Default)", "White", "Sans-Serif", "Outline", "Default"])
        #expect(prefs.optionGroups[1].options.allSatisfy { $0.swatch != nil })
        #expect(prefs.optionGroups.filter { $0.title != "Color" }.allSatisfy { $0.options.allSatisfy { $0.swatch == nil } })

        prefs.pick(try #require(prefs.optionGroups[1].options.first { $0.title == "Yellow" }))
        prefs.pick(try #require(prefs.optionGroups[4].options.first { $0.title == "High" }))
        #expect(Self.marked(prefs) == ["100% (Default)", "Yellow", "Sans-Serif", "Outline", "High"])
        try await world.until { () async in world.persistedSubtitleStyle == prefs.style }

        await world.relaunch()
        try await world.until { Self.marked(world.app.subtitlePreferences) == ["100% (Default)", "Yellow", "Sans-Serif", "Outline", "High"] }
    }

    // Changed: the colour match ignored opacity, so White was marked for a see-through white, and
    // picking it changed the subtitles while the menu showed no change.
    @Test("A saved colour that is none of the options, by hue or by opacity, marks no colour; the other lists still mark theirs")
    func savedColourOffTheList() async throws {
        let seeThroughWhite = SubtitleStyle.standard.with {
            $0.foreground = .init(red: 0.92, green: 0.92, blue: 0.92, alpha: 0.5)
            $0.fontScale = 1.5
        }
        let world = try await AppWorld.launch(savedSettings: [
            SubtitlePreferences.key.name: try JSONEncoder().encode(seeThroughWhite),
        ])
        let prefs = world.app.subtitlePreferences
        try await world.until { prefs.style == seeThroughWhite }

        #expect(Self.marked(prefs) == ["150%", "Sans-Serif", "Outline", "Default"])

        prefs.pick(try #require(prefs.optionGroups[1].options.first { $0.title == "White" }))
        #expect(prefs.style.foreground == SubtitleStyle.standard.foreground)
        #expect(Self.marked(prefs) == ["150%", "White", "Sans-Serif", "Outline", "Default"])
    }

    private static func marked(_ prefs: SubtitlePreferences) -> [String] {
        prefs.optionGroups.flatMap { $0.options.filter(\.isSelected).map(\.title) }
    }
}
