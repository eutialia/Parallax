import Foundation
import ParallaxPlayback

public nonisolated protocol SettingsOption: Identifiable where ID == String {
    var title: String { get }
    var isSelected: Bool { get }
}

/// One choice in the Subtitles menu, and whether the saved style is on it.
public nonisolated struct SubtitleOption: SettingsOption, Hashable, Sendable {
    public let title: String
    public let isSelected: Bool
    /// The fill a colour row's swatch shows; nil for every other row.
    public let swatch: SubtitleStyle.RGBA?
    /// The style picking it saves.
    let picks: SubtitleStyle

    public var id: String { title }
}

/// One list of the Subtitles menu: Size, Color, Font, Background or Position.
public nonisolated struct SubtitleOptionGroup: Identifiable, Hashable, Sendable {
    public let title: String
    /// What the list changes, under it.
    public let caption: String
    public let options: [SubtitleOption]

    public var id: String { title }

    /// The menu's lists, each marking the option `style` is on.
    public static func all(for style: SubtitleStyle) -> [SubtitleOptionGroup] {
        SubtitleOptions.groups(for: style)
    }
}

extension SubtitlePreferences {
    /// The menu's lists, each marking the option the saved style is on.
    public var optionGroups: [SubtitleOptionGroup] { SubtitleOptionGroup.all(for: style) }

    public func pick(_ option: SubtitleOption) {
        update(option.picks)
    }
}

nonisolated enum SubtitleOptions {
    static let sizes: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    /// Standard caption colours toned for tone-mapped HDR, as the off-white default is, rather than
    /// peak primaries. White is the default.
    static let colors: [(title: String, rgba: SubtitleStyle.RGBA)] = [
        ("White", SubtitleStyle.standard.foreground),
        ("Yellow", .init(red: 1.0, green: 0.93, blue: 0.30)),
        ("Cyan", .init(red: 0.45, green: 0.90, blue: 0.96)),
        ("Green", .init(red: 0.50, green: 0.92, blue: 0.55)),
    ]

    static let fonts: [(title: String, design: SubtitleFontDesign)] = [
        ("Sans-Serif", .sansSerif),
        ("Serif", .serif),
    ]

    static let backgrounds: [(title: String, value: SubtitleBackground)] = [
        ("Outline", .outline),
        ("Opaque Box", .opaqueBox),
    ]

    static let positions: [(title: String, ratio: Double)] = [
        ("Default", 0),
        ("Low", 0.06),
        ("Medium", 0.12),
        ("High", 0.18),
    ]

    static func groups(for style: SubtitleStyle) -> [SubtitleOptionGroup] {
        [
            SubtitleOptionGroup(
                title: "Size",
                caption: "Plain subtitles render at this size in every video and orientation.",
                options: sizes.map { scale in
                    option(sizeTitle(scale), selected: same(style.fontScale, scale), style.with { $0.fontScale = scale })
                }
            ),
            SubtitleOptionGroup(
                title: "Color",
                caption: "The fill color for plain subtitles.",
                options: colors.map { color in
                    option(color.title, selected: same(style.foreground, color.rgba),
                           style.with { $0.foreground = color.rgba }, swatch: color.rgba)
                }
            ),
            SubtitleOptionGroup(
                title: "Font",
                caption: "The typeface for plain subtitles.",
                options: fonts.map { font in
                    option(font.title, selected: style.fontDesign == font.design, style.with { $0.fontDesign = font.design })
                }
            ),
            SubtitleOptionGroup(
                title: "Background",
                caption: "The outline or box that keeps plain subtitles readable.",
                options: backgrounds.map { background in
                    option(background.title, selected: style.background == background.value,
                           style.with { $0.background = background.value })
                }
            ),
            SubtitleOptionGroup(
                title: "Position",
                caption: "Raises plain subtitles from the bottom of the screen.",
                options: positions.map { position in
                    option(position.title, selected: same(style.verticalOffsetRatio, position.ratio),
                           style.with { $0.verticalOffsetRatio = position.ratio })
                }
            ),
        ]
    }

    /// "100% (Default)", "75%".
    static func sizeTitle(_ scale: Double) -> String {
        let percent = Int((scale * 100).rounded())
        return same(scale, 1.0) ? "\(percent)% (Default)" : "\(percent)%"
    }

    static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }

    /// Every channel, alpha included: a saved colour at another opacity is not the option.
    static func same(_ a: SubtitleStyle.RGBA, _ b: SubtitleStyle.RGBA) -> Bool {
        [a.red - b.red, a.green - b.green, a.blue - b.blue, a.alpha - b.alpha].allSatisfy { abs($0) < 0.01 }
    }

    private static func option(
        _ title: String, selected: Bool, _ picks: SubtitleStyle, swatch: SubtitleStyle.RGBA? = nil
    ) -> SubtitleOption {
        SubtitleOption(title: title, isSelected: selected, swatch: swatch, picks: picks)
    }
}
