import Foundation
import ParallaxSubtitles
import Testing

/// Every renderer in the process draws from one font library: the player's subtitle and
/// the Settings preview at once, and each subtitle picked after the last.
@Suite("Shared font library", .timeLimit(.minutes(1)))
struct SharedFontLibraryTests {
    /// `zh-arial.ass` and `zh-mincho.ass` draw the same Chinese line, one from the sans face
    /// and one from the serif.
    @Test("two subtitles drawing at once, the player's and the Settings preview's, each draw their own text")
    func twoSubtitlesDrawAtOnce() async throws {
        let sansAlone = try await drawing(of: "zh-arial.ass", at: 1.5)
        let serifAlone = try await drawing(of: "zh-mincho.ass", at: 1.5)
        let sans = try await loaded("zh-arial.ass")
        let serif = try await loaded("zh-mincho.ass")

        let drawn = try await withThrowingTaskGroup(of: (Bool, Drawing).self) { group in
            for _ in 0..<20 {
                group.addTask { (true, try await sans.drawing(at: 1.5)) }
                group.addTask { (false, try await serif.drawing(at: 1.5)) }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }

        #expect(sansAlone != serifAlone)
        #expect(drawn.count == 40)
        for (isSans, drawing) in drawn {
            #expect(drawing == (isSans ? sansAlone : serifAlone))
        }
    }

    /// `embedded-font.undecodable.ass` attaches a font whose only glyph, A, is a solid square,
    /// and names it as its style font. Its dialogue holds 0x81 before a comma, a byte no
    /// candidate encoding reads there, so no decode takes the file and libass sees it as written,
    /// the style's font name untranslated. A file that decodes has its font names moved onto the
    /// bundle, and could never reach the attachment. `no-fonts.undecodable.ass` is the same file
    /// without the attachment, drawn before and after it.
    @Test("a subtitle's embedded font is never drawn, by that subtitle or a later one")
    func embeddedFontIsNeverDrawn() async throws {
        let before = try await drawing(of: "no-fonts.undecodable.ass", at: 1.5)
        let carrier = try await drawing(of: "embedded-font.undecodable.ass", at: 1.5)
        let after = try await drawing(of: "no-fonts.undecodable.ass", at: 1.5)

        #expect(before.isBlank == false)
        #expect(carrier == before)
        #expect(after == before)
    }

    /// The Chinese faces join the library the first time a track needs them, after the
    /// renderer that later needs them was made. The library lives as long as the process and
    /// any other Chinese case would register them first, so the case runs in a process of its own.
    @Test("a second Chinese subtitle in the same session draws its Chinese")
    func laterChineseSubtitleDrawsItsChinese() async {
        await #expect(processExitsWith: .success) {
            let subtitle = try await loaded("sidecar.srt")
            _ = try await subtitle.drawing(at: 1.5)

            try await subtitle.renderer.load(try fixture("zh-simple.srt"), format: .srt)

            let late = try await subtitle.drawing(at: 1.5)
            if late != (try await drawing(of: "zh-simple.srt", at: 1.5)) { exit(EXIT_FAILURE) }
        }
    }
}
