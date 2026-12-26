import Foundation
import NaturalLanguage

/// Recovers the text of a subtitle file that predates UTF-8, authored or converted.
///
/// GBK/GB18030, Big5, Shift_JIS, EUC-KR and Windows-1252 files are still everywhere, and
/// handing their raw bytes to libass' own iconv path renders them — but past
/// our font machinery: the substitution pre-pass cannot parse them, so every
/// style collapses onto `default_family` and every line onto the bare (Japanese)
/// face. Decoding here puts them back on the normal path.
///
/// Sniffing is unavoidable and cannot be done on bytes alone: Big5 text is
/// almost entirely *valid* GB18030, so "the first encoding that decodes" would
/// silently pick mojibake (measured: 這是一段繁體… decodes as 硂琌琿羉砰… with no
/// replacement character in sight). What separates them is the RESULT — real
/// text scores as a language the encoding actually serves, mojibake does not,
/// and where both score the recognizer's confidence separates them. Candidates
/// are ordered narrowest-first so the near-universal GB18030 only wins when
/// nothing more specific claims the bytes.
enum ASSTextEncoding {

    struct Candidate {
        let encoding: String.Encoding
        /// The languages this encoding exists to carry. A decode whose text
        /// reads as anything else is mojibake by definition.
        let languages: Set<NLLanguage>
        /// How sure the recognizer must be. A single-byte encoding decodes any bytes into
        /// some Latin letters, and the recognizer names a language for them at low
        /// confidence; only a high score says the letters were words.
        var minimumConfidence = 0.0
    }

    /// Windows' own Korean and Traditional Chinese code pages, not EUC-KR and Big5: they hold
    /// every character of those and the ones Windows adds, such as 쫒 and 裏.
    static let candidates: [Candidate] = [
        Candidate(encoding: encoding(.dosJapanese), languages: [.japanese]),
        Candidate(encoding: encoding(.dosKorean), languages: [.korean]),
        Candidate(encoding: encoding(.dosChineseTrad), languages: [.traditionalChinese]),
        Candidate(
            encoding: encoding(.GB_18030_2000),
            languages: [.simplifiedChinese, .traditionalChinese]
        ),
        // Last: a single-byte encoding decodes nearly any bytes, so it may only claim a file
        // that none of the double-byte ones does.
        Candidate(
            encoding: .windowsCP1252,
            languages: [.english, .french, .german, .spanish, .italian, .portuguese, .dutch,
                        .danish, .swedish, .norwegian, .finnish, .catalan],
            minimumConfidence: 0.9
        ),
    ]

    private static func encoding(_ cf: CFStringEncodings) -> String.Encoding {
        String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cf.rawValue))
        )
    }

    /// The text of `data`, or nil when it is in no encoding read here.
    static func text(of data: Data) -> String? {
        // UTF-16 only by its byte order mark. English in UTF-16 is nearly valid UTF-8, so it has
        // to be asked first.
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return utf8(data) ?? decoded(data)
    }

    /// UTF-8 first, and forgivingly: one corrupt byte in a megabyte of UTF-8 is
    /// a damaged file, not a legacy one, and sending it to the sniffer would
    /// mangle the whole script into confident nonsense. A lossy decode is
    /// accepted when the replacement characters are a rounding error; anything
    /// more is left for `decoded`.
    static func utf8(_ data: Data) -> String? {
        if let strict = String(data: data, encoding: .utf8) { return strict }
        let lossy = String(decoding: data, as: UTF8.self)
        let scalars = lossy.unicodeScalars.count
        guard scalars > 0 else { return nil }
        // One damaged scalar is always a rounding error, whatever the length —
        // a short cue file has no room for a thousandth. A legacy-encoded
        // script fails this by two orders of magnitude: nearly every non-ASCII
        // byte comes back as U+FFFD.
        let damaged = lossy.unicodeScalars.count { $0 == "\u{FFFD}" }
        return damaged <= max(1, scalars / 1000) ? lossy : nil
    }

    /// The first candidate whose decode reads as a language it exists to carry,
    /// or nil when none does — in which case the bytes are not one of these
    /// scripts and libass should see them raw.
    ///
    /// FIRST-qualifying, not best-scoring: the candidates are ordered
    /// narrowest-first, and "narrowest that claims the bytes" is the whole rule.
    /// Comparing confidences across encodings compares numbers the recognizer
    /// never meant to be comparable, and it let the near-universal GB18030 take
    /// Big5 text whenever its mojibake happened to score higher.
    static func decoded(_ data: Data) -> String? {
        // Scored on a prefix: the recognizer settles long before a full track,
        // and four decodes of a multi-thousand-cue script would otherwise be
        // paid in full four times.
        let sample = data.prefix(scoringSampleBytes)
        for candidate in candidates {
            guard let scored = decode(sample, as: candidate.encoding),
                  let (language, confidence) = dominantLanguage(of: scored),
                  candidate.languages.contains(language),
                  confidence >= candidate.minimumConfidence,
                  // The sample may have been cut mid-character; the text handed
                  // on is always a decode of the whole file.
                  let full = String(data: data, encoding: candidate.encoding)
            else { continue }
            return full
        }
        return nil
    }

    /// Decodes `data` and rejects anything with a replacement character in it —
    /// the marker of bytes the encoding does not actually describe.
    ///
    /// Up to three trailing bytes are dropped before giving up: the scoring
    /// sample is cut at a byte count, which lands mid-character in a
    /// double-byte encoding roughly half the time, and that is a truncation
    /// artefact rather than evidence about the encoding.
    private static func decode(_ data: Data, as encoding: String.Encoding) -> String? {
        for dropped in 0..<4 {
            guard let text = String(data: data.dropLast(dropped), encoding: encoding) else {
                continue
            }
            if !text.contains("\u{FFFD}") { return text }
        }
        return nil
    }

    /// Scored on the DIALOGUE only: an ASS script's headers, timecodes and
    /// style rows are ASCII whatever the encoding, and they dilute a short
    /// track's evidence into noise. An SRT or WebVTT file has no Dialogue line
    /// and is scored whole.
    private static func dominantLanguage(of script: String) -> (NLLanguage, Double)? {
        let dialogue = ASSScriptScan.scan(script: script).plainLines.joined(separator: "\n")
        let sample = dialogue.isEmpty ? script : dialogue
        guard !sample.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        return recognizer.languageHypotheses(withMaximum: 1)
            .max(by: { $0.value < $1.value })
            .map { ($0.key, $0.value) }
    }

    /// Enough bytes for the recognizer to settle on any real script.
    private static let scoringSampleBytes = 16_384
}
