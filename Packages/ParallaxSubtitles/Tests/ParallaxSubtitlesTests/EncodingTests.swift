import Foundation
import ParallaxSubtitles
import Testing

/// Authored files arrive in whatever encoding their author's system used. Each case draws a
/// file next to its UTF-8 twin, so a wrong decode shows as different glyphs.
@Suite("Encodings", .timeLimit(.minutes(1)))
struct EncodingTests {
    static func drawings(of path: String) async throws -> [Drawing] {
        let subtitle = try await loaded(path)
        return try await [1.5, 2.5, 3.5].asyncMap { try await subtitle.drawing(at: $0) }
    }

    @Test("a GBK, Big5, Shift_JIS or EUC-KR authored file draws the same as its UTF-8 twin", arguments: [
        "gbk", "big5", "shift-jis", "euc-kr",
    ])
    func legacyEncodingDrawsLikeItsTwin(name: String) async throws {
        let legacy = try await Self.drawings(of: "legacy/\(name).ass")
        let twin = try await Self.drawings(of: "legacy/\(name).utf8.ass")

        try #require(twin.allSatisfy { $0.isBlank == false })
        #expect(legacy == twin)
    }

    /// Chinese, Japanese and Korean releases on a share often carry an SRT saved in the
    /// encoding of their author's system; French, German and the other western European ones
    /// carry Windows-1252 as often as UTF-8. Each Windows-1252 file holds a cue drawn from
    /// 0x80–0x9F, where it parts from ISO-8859-1.
    @Test("a GBK, Big5, Shift_JIS, EUC-KR or Windows-1252 SRT or WebVTT sidecar draws the same as its UTF-8 twin", arguments: [
        "gbk", "big5", "shift-jis", "euc-kr", "cp1252-fr", "cp1252-de",
    ], ["srt", "vtt"])
    func legacySidecarDrawsLikeItsTwin(name: String, format: String) async throws {
        let twin = try await Self.drawings(of: "legacy/\(name).utf8.\(format)")
        try #require(twin.allSatisfy { $0.isBlank == false })

        #expect(try await Self.drawings(of: "legacy/\(name).\(format)") == twin)
    }

    /// 쫒 is a common misspelling EUC-KR has no room for, and 裏 is missing from Big5; Windows'
    /// code pages hold both.
    @Test("a Korean or Traditional Chinese SRT with a character only Windows' code page has draws the same as its UTF-8 twin", arguments: ["cp949", "cp950"])
    func windowsCodePagesDrawLikeTheirTwins(name: String) async throws {
        let twin = try await Self.drawings(of: "legacy/\(name).utf8.srt")
        try #require(twin.allSatisfy { $0.isBlank == false })

        #expect(try await Self.drawings(of: "legacy/\(name).srt") == twin)
    }

    /// What Windows Notepad saves as Unicode.
    @Test("a UTF-16 file draws the same as its UTF-8 twin, in either byte order", arguments: ["utf-16le", "utf-16be"], ["srt", "ass"])
    func utf16DrawsLikeItsTwin(name: String, format: String) async throws {
        let twin = try await Self.drawings(of: "legacy/euc-kr.utf8.\(format)")
        try #require(twin.allSatisfy { $0.isBlank == false })

        #expect(try await Self.drawings(of: "legacy/\(name).\(format)") == twin)
    }

    /// The damaged byte sits in a comment line of the header.
    @Test("a UTF-8 authored file with one damaged byte draws the same as the clean file")
    func oneDamagedByteDrawsLikeTheCleanFile() async throws {
        let clean = try await drawing(of: "utf8-clean.ass", at: 1.5)

        #expect(!clean.isBlank)
        #expect(try await drawing(of: "utf8-one-bad-byte.ass", at: 1.5) == clean)
    }

    @Test("a Latin-1 authored file is not drawn as Chinese")
    func latin1IsNotDrawnAsChinese() async throws {
        let twin = try await drawing(of: "latin1.utf8.ass", at: 1.5)

        #expect(!twin.isBlank)
        #expect(try await drawing(of: "latin1.ass", at: 1.5) == twin)
    }
}
