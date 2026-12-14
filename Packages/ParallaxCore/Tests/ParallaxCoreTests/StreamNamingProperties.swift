import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

/// How a server's codec and language strings are read, and what a track's labels say.
@Suite("How stream metadata is read and named")
struct StreamNamingProperties {
    private static let runs = 400

    /// Servers spell a codec cased ("HEVC"), punctuated ("H.264", "E-AC-3") and aliased ("hvc1").
    private static let videoSpellings: [VideoCodec: [String]] = [
        .h264: ["h264", "avc", "avc1"], .hevc: ["hevc", "h265", "hvc1"], .av1: ["av1"], .vp9: ["vp9"],
        .vc1: ["vc1"], .mpeg2video: ["mpeg2video", "mpeg2"],
    ]
    private static let audioSpellings: [AudioCodec: [String]] = [
        .aac: ["aac"], .ac3: ["ac3"], .eac3: ["eac3", "ec3"], .flac: ["flac"], .mp3: ["mp3"], .opus: ["opus"],
        .dts: ["dts", "dca"], .trueHD: ["truehd"],
    ]
    private static let unknownVideo = ["", "vp8", "h26", "h2645", "avc2", "mpeg4", "unknown-codec", "theora"]
    private static let unknownAudio = ["", "pcm", "vorbis", "aac3", "dts-hd", "alac", "mp2"]

    private static func garble(_ spelling: String, with mark: Character, _ random: inout SeededGenerator) -> String {
        var characters = Array(Bool.random(using: &random) ? spelling.uppercased() : spelling)
        if characters.count > 1, Bool.random(using: &random) {
            characters.insert(mark, at: Int.random(in: 1..<characters.count, using: &random))
        }
        return String(characters)
    }

    @Test("every codec spelling a server sends reads as its codec, in any case and punctuation, and nothing else reads as one")
    func codecsParse() {
        var random = SeededGenerator(seed: 0xC0DEC)
        #expect(Set(Self.videoSpellings.keys) == Set(VideoCodec.allCases) && Set(Self.audioSpellings.keys) == Set(AudioCodec.allCases))
        for _ in 0..<Self.runs {
            let video = VideoCodec.allCases.randomElement(using: &random)!
            let audio = AudioCodec.allCases.randomElement(using: &random)!
            #expect(VideoCodec(identifier: video.rawValue) == video)
            #expect(AudioCodec(identifier: audio.rawValue) == audio)
            let videoSpelling = Self.garble(Gen.pick(Self.videoSpellings[video]!, &random), with: ".", &random)
            let audioSpelling = Self.garble(Gen.pick(Self.audioSpellings[audio]!, &random), with: "-", &random)
            #expect(VideoCodec(identifier: videoSpelling) == video, "\(videoSpelling)")
            #expect(AudioCodec(identifier: audioSpelling) == audio, "\(audioSpelling)")
            let unknown = Self.garble(Gen.pick(Self.unknownVideo, &random), with: ".", &random)
            #expect(VideoCodec(identifier: unknown) == nil, "\(unknown)")
            let unknownAudio = Self.garble(Gen.pick(Self.unknownAudio, &random), with: "-", &random)
            #expect(AudioCodec(identifier: unknownAudio) == nil, "\(unknownAudio)")
        }
    }

    private static let audioNames = ["aac": "AAC", "ac3": "Dolby Digital", "eac3": "Dolby Digital+", "truehd": "TrueHD",
                                     "dts": "DTS", "flac": "FLAC", "alac": "ALAC", "mp3": "MP3", "mp2": "MP2",
                                     "opus": "Opus", "vorbis": "Vorbis", "pcm_s16le": "PCM", "pcm_s24le": "PCM"]
    private static let subtitleNames = ["subrip": "SRT", "srt": "SRT", "ass": "ASS", "ssa": "SSA", "webvtt": "VTT",
                                        "vtt": "VTT", "mov_text": "Timed Text", "tx3g": "Timed Text", "ttml": "TTML",
                                        "smi": "SAMI", "sami": "SAMI", "microdvd": "SUB", "pgssub": "PGS",
                                        "hdmv_pgs_subtitle": "PGS", "dvdsub": "VobSub", "dvd_subtitle": "VobSub",
                                        "vobsub": "VobSub", "dvbsub": "DVB", "dvb_subtitle": "DVB"]
    private static let unknownCodecs = ["exotic", "wma", "eia_608", "x-unknown"]

    /// A codec the table doesn't know reads as its own identifier, uppercased: an honest label,
    /// never a blank one. DTS's tier lives in the profile, which is shown when it names one.
    @Test("a codec or format reads as the name people know it by, in any case, its identifier uppercased when unknown, and nothing when absent")
    func codecNames() {
        var random = SeededGenerator(seed: 0xA0D1)
        for _ in 0..<Self.runs {
            let known = Gen.pick(Self.audioNames.keys.sorted(), &random), unknown = Gen.pick(Self.unknownCodecs, &random)
            let cased = { (code: String) in Bool.random(using: &random) ? code.uppercased() : code }
            #expect(TrackDisplay.audioCodecName(codec: cased(known)) == Self.audioNames[known])
            #expect(TrackDisplay.audioCodecName(codec: cased(unknown)) == unknown.uppercased())
            let subtitle = Gen.pick(Self.subtitleNames.keys.sorted(), &random)
            #expect(TrackDisplay.subtitleFormatName(cased(subtitle)) == Self.subtitleNames[subtitle])
            #expect(TrackDisplay.subtitleFormatName(cased(unknown)) == unknown.uppercased())
            let profile = Gen.pick(["DTS-HD MA", "DTS-HD HRA", "DTS:X", " dts-es ", "LC", "", "Atmos"], &random)
            let dts = TrackDisplay.audioCodecName(codec: cased("dts"), profile: profile)
            let trimmed = profile.trimmingCharacters(in: .whitespaces)
            #expect(dts == (trimmed.uppercased().hasPrefix("DTS") ? trimmed : "DTS"), "\(profile)")
        }
        for absent in [nil, ""] as [String?] {
            #expect(TrackDisplay.audioCodecName(codec: absent) == nil && TrackDisplay.subtitleFormatName(absent) == nil)
        }
    }

    @Test("a channel count reads as its layout, mono at one or fewer, and as a bare count when it has no common name")
    func channelLayouts() {
        let named = [2: "Stereo", 3: "2.1", 6: "5.1", 7: "6.1", 8: "7.1"]
        for channels in -1...24 {
            let expected = channels <= 1 ? "Mono" : named[channels] ?? "\(channels)ch"
            #expect(TrackDisplay.channelLayout(channels) == expected)
        }
        #expect(TrackDisplay.channelLayout(nil) == nil)
    }

    private static func stream(_ kind: MediaStreamInfo.Kind, _ random: inout SeededGenerator) -> MediaStreamInfo {
        let codecs = audioNames.keys.sorted() + subtitleNames.keys.sorted() + unknownCodecs + ["h264", "PGS", "Hdmv_Pgs", "pgs_subtitle"]
        return MediaStreamInfo(
            index: Int.random(in: 0...40, using: &random), kind: kind,
            displayTitle: Gen.maybe(Gen.pick(["English - SDH - Default", "  Japanese  ", "", " - Default", "Dolby Atmos"], &random), &random),
            title: Gen.maybe(Gen.pick(["Director's Commentary", "  ", "", "Signs & Songs - Default"], &random), &random),
            language: Gen.maybe(Gen.pick(["eng", "jpn", "und", "", "zh-Hans", "fre", "qaa", "MIS"], &random), &random),
            codec: Gen.maybe(Gen.pick(codecs, &random), &random), channels: Gen.maybe(Int.random(in: 0...10, using: &random), &random),
            isExternal: Bool.random(using: &random), isForced: false, isDefault: false,
            profile: Gen.maybe("DTS-HD MA", &random))
    }

    /// The menu says who a track is; what it is made of goes on the detail line, never into the name.
    @Test("a track's name is never blank, padded, or marked Default, and falls to its number only when nothing names it")
    func menuNames() {
        var random = SeededGenerator(seed: 0x3E2A)
        for _ in 0..<Self.runs {
            let track = Self.stream(Gen.pick([.audio, .subtitle], &random), &random)
            let name = track.menuLabel
            #expect(name.isEmpty == false, "\(name)")
            #expect(name == name.trimmingCharacters(in: .whitespacesAndNewlines), "\(name)")
            #expect(name.hasSuffix(" - Default") == false, "\(name)")
            #expect(track.id == track.index)
            let named = [track.title, track.displayTitle].contains { ($0?.trimmingCharacters(in: .whitespaces) ?? "").isEmpty == false }
                || TrackDisplay.languageName(track.language) != nil
            #expect((name == "Track \(track.index)") == (named == false), "\(name)")
            #expect(track.preferredMenuName() == (named ? name : nil))
        }
    }

    /// Titles remuxes give their tracks, each saying only what the track is made of or its language.
    private static let formatTitles = [
        "DTS-HD MA 5.1", "DD 5.1", "DD+ 7.1", "Dolby Digital Plus 7.1 Atmos", "AC-3 5.1 @ 640 kbps", "TrueHD 7.1 Atmos",
        "DTS:X", "E-AC-3", "AAC 2.0", "FLAC 24-bit", "Surround 5.1", "Stereo", "DTS-HD Master Audio / 5.1 / 48 kHz",
        "dts-es 6.1", "LPCM 2.0", "Dolby TrueHD/Atmos Audio", "5.1", "English", "English DTS 5.1", "DTS 5.1 (eng)",
        "DD 5.1 - Default",
    ]
    private static let tellingTitles = [
        "Director's Commentary", "Commentary DD 2.0", "Isolated Score", "Theatrical Mix", "日本語吹替", "Signs & Songs - Default",
    ]

    @Test("an audio track is named by its language, with its title after it only when the title says more than the language and the format; a title that says more and names the language stands alone; one with no language is named by its title")
    func audioNames() {
        var random = SeededGenerator(seed: 0xA7D10)
        for _ in 0..<Self.runs {
            let telling = Bool.random(using: &random)
            let title = Gen.pick(telling ? Self.tellingTitles : Self.formatTitles, &random)
            let shown = title.hasSuffix(" - Default") ? String(title.dropLast(10)) : title

            #expect(TrackDisplay.audioName(title: title, language: "eng") == (telling ? "English — \(shown)" : "English"), "\(title)")
            for unsaid in [nil, "", "und"] as [String?] {
                #expect(TrackDisplay.audioName(title: title, language: unsaid) == shown, "\(title)")
                #expect(TrackDisplay.audioName(title: Gen.pick([nil, "", "  "], &random), language: unsaid) == nil)
            }
            #expect(TrackDisplay.audioName(title: Gen.pick([nil, "", "  "], &random), language: "eng") == "English")
            let stream = MediaStreamInfo(
                index: 3, kind: .audio, displayTitle: "English - DTS-HD MA - 5.1", title: title, language: "eng",
                codec: "dts", channels: 6, isExternal: false, isForced: false, isDefault: false)
            #expect(stream.menuLabel == TrackDisplay.audioName(title: title, language: "eng"))
        }
        #expect(TrackDisplay.audioName(title: "日本語", language: "jpn") == TrackDisplay.languageName("jpn"))
        #expect(TrackDisplay.audioName(title: "Français DD 5.1", language: "fre") == TrackDisplay.languageName("fre"))
        for own in ["English Commentary", "Commentary (English)", "English (United States)", "Français — Commentaire"] {
            #expect(TrackDisplay.audioName(title: own, language: own.hasPrefix("F") ? "fre" : "en-US") == own)
        }
        #expect(TrackDisplay.audioName(title: "Commentary (eng)", language: "eng") == "English — Commentary (eng)")
    }

    /// Titles remuxes give their subtitles, each saying only the kind, the format or the language.
    private static let kindTitles: [(title: String, sdh: Bool, forced: Bool)] = [
        ("SDH", true, false), ("Forced", false, true), ("Full", false, false), ("English (SDH)", true, false),
        ("English [Forced]", false, true), ("CC", true, false), ("Hearing Impaired", true, false), ("English", false, false),
        ("Full Subtitles", false, false), ("SRT", false, false), ("Closed Captions", true, false), ("English HI", true, false),
        ("PGS - Default", false, false), ("Subtitles for the Deaf and Hard of Hearing", true, false),
    ]
    private static let tellingSubtitleTitles = [
        "Signs & Songs", "Commentary", "Signs & Songs - Default", "Forced Signs", "Director's Commentary SDH", "简体中文",
    ]

    @Test("a subtitle is named by its language, with its title after it only when the title says more than the language, the kind and the format; one with no language is named by its title; and a title that says SDH or Forced marks the track so")
    func subtitleNames() {
        var random = SeededGenerator(seed: 0x5DB)
        for _ in 0..<Self.runs {
            let kind = Gen.pick(Self.kindTitles, &random)
            #expect(TrackDisplay.subtitleName(title: kind.title, language: "eng") == "English", "\(kind.title)")
            #expect(TrackDisplay.subtitleMarks(inTitle: kind.title) == (kind.sdh, kind.forced), "\(kind.title)")
            let telling = Gen.pick(Self.tellingSubtitleTitles, &random)
            let shown = telling.hasSuffix(" - Default") ? String(telling.dropLast(10)) : telling
            #expect(TrackDisplay.subtitleName(title: telling, language: "eng") == "English — \(shown)", "\(telling)")
            for title in [kind.title, telling] {
                let stripped = title.hasSuffix(" - Default") ? String(title.dropLast(10)) : title
                #expect(TrackDisplay.subtitleName(title: title, language: Gen.pick([nil, "", "und"], &random)) == stripped)
                let stream = MediaStreamInfo(
                    index: 4, kind: .subtitle, displayTitle: "English - SUBRIP", title: title, language: "eng",
                    codec: "subrip", channels: nil, isExternal: false, isForced: false, isDefault: false)
                #expect(stream.menuLabel == TrackDisplay.subtitleName(title: title, language: "eng"))
            }
            #expect(TrackDisplay.subtitleName(title: Gen.pick([nil, "", "  "], &random), language: "eng") == "English")
            #expect(TrackDisplay.subtitleName(title: Gen.pick([nil, "", "  "], &random), language: nil) == nil)
        }
        #expect(TrackDisplay.subtitleMarks(inTitle: nil) == (false, false))
        #expect(TrackDisplay.subtitleMarks(inTitle: "Signs & Songs") == (false, false))
        #expect(TrackDisplay.subtitleMarks(inTitle: "Director's Commentary SDH") == (true, false))
        #expect(TrackDisplay.subtitleName(title: "English Signs & Songs", language: "eng") == "English Signs & Songs")
        #expect(TrackDisplay.subtitleName(title: "English (US) SDH", language: "en-US") == "English")
        #expect(TrackDisplay.subtitleMarks(saidBy: ["en", "hi"]) == (true, false))
        #expect(TrackDisplay.subtitleMarks(saidBy: ["forced", "signs"]) == (false, true))
    }

    @Test("a track's detail line is its codec, then its layout or where the subtitle lives; a video track has none")
    func detailLabels() {
        var random = SeededGenerator(seed: 0xDE7A)
        for _ in 0..<Self.runs {
            let kind = Gen.pick([MediaStreamInfo.Kind.audio, .subtitle, .video, .other], &random)
            let track = Self.stream(kind, &random)
            let parts: [String?] = switch kind {
            case .audio: [TrackDisplay.audioCodecName(codec: track.codec, profile: track.profile), TrackDisplay.channelLayout(track.channels)]
            case .subtitle: [TrackDisplay.subtitleFormatName(track.codec), track.isExternal ? "External" : "Embedded"]
            case .video, .other: []
            }
            let expected = parts.compactMap(\.self)
            #expect(track.trackDetailLabel == (expected.isEmpty ? nil : expected.joined(separator: " · ")))
        }
    }

    /// A picture track misread as text gets a sidecar URL built for it and renders nothing; a
    /// text track misread as a picture forces a burn-in transcode it never needed.
    @Test("a subtitle is a picture exactly when its codec, in any case, is a picture format; nothing else is")
    func imageSubtitles() {
        var random = SeededGenerator(seed: 0x1A6E)
        let pictures = MediaStreamInfo.imageSubtitleCodecs + ["pgs", "pgs_subtitle", "hdmv_pgs"]
        let text = ["subrip", "ass", "ssa", "webvtt", "mov_text", "ttml", "eia_608"]
        for _ in 0..<Self.runs {
            let isPicture = Bool.random(using: &random)
            var codec: String? = Gen.pick(isPicture ? pictures : text, &random)
            if Bool.random(using: &random) { codec = codec?.uppercased() }
            if !isPicture, Int.random(in: 0..<4, using: &random) == 0 { codec = nil }
            let kind = Gen.pick([MediaStreamInfo.Kind.subtitle, .subtitle, .audio, .video, .other], &random)
            let track = MediaStreamInfo(index: 1, kind: kind, displayTitle: nil, language: nil, codec: codec,
                                        channels: nil, isExternal: false, isForced: false, isDefault: false)
            #expect(track.isImageSubtitle == (kind == .subtitle && isPicture), "\(kind) \(String(describing: codec))")
        }
    }

    /// Jellyfin's 639-2 ("eng", "fre"), its terminologic twin ("fra"), AVFoundation's BCP-47
    /// ("en-US", "zh_Hans") and an unknown code ("qaa") must all compare as people read them.
    @Test("two language tags match exactly when they name one language, whatever their form, case or separator")
    func languagesMatch() {
        var random = SeededGenerator(seed: 0x1A6)
        let languages = [["en", "eng", "en-US", "EN_gb"], ["fr", "fra", "fre", "fr-CA"], ["de", "deu", "ger", "de_AT"],
                         ["zh", "zho", "chi", "zh-Hant", "zh_Hans"], ["nl", "nld", "dut"], ["cs", "ces", "cze"],
                         ["ja", "jpn"], ["qaa", "QAA"]]
        for _ in 0..<Self.runs {
            let first = Int.random(in: 0..<languages.count, using: &random), second = Int.random(in: 0..<languages.count, using: &random)
            let a = Gen.pick(languages[first], &random), b = Gen.pick(languages[second], &random)
            #expect(TrackLanguage.matches(a, b) == (first == second), "\(a) \(b)")
            #expect(TrackLanguage.matches(a, b) == TrackLanguage.matches(b, a))
            #expect(TrackLanguage.matches(a, a))
            #expect(TrackLanguage.matches(a, Gen.pick([nil, ""], &random)) == false)
            #expect(TrackLanguage.matches(Gen.pick([nil, ""], &random), a) == false)
        }
    }

    @Test("a script subtag reads Titlecase in either separator and any case, and only a four-letter second subtag is one")
    func scripts() {
        var random = SeededGenerator(seed: 0x5C21)
        let tagged = ["zh-Hans": "Hans", "zh-Hant": "Hant", "sr-Latn": "Latn", "sr-Cyrl-RS": "Cyrl", "pa-Arab": "Arab"]
        let plain = ["zh", "zh-CN", "en-US", "es-419", "pt-BR", "de-1996", "", "zh-Han5"]
        for _ in 0..<Self.runs {
            let (tag, script) = Gen.pick(tagged.sorted { $0.key < $1.key }, &random)
            var form = Bool.random(using: &random) ? tag.replacingOccurrences(of: "-", with: "_") : tag
            form = Gen.pick([form, form.uppercased(), form.lowercased()], &random)
            #expect(TrackLanguage.script(form) == script, "\(form)")
            #expect(TrackLanguage.script(Gen.pick(plain, &random)) == nil)
        }
        #expect(TrackLanguage.script(nil) == nil)
    }

    /// Muxers write either separator; a script must keep "Chinese, Simplified" apart from
    /// "Chinese, Traditional", and the codes that name no language have no name.
    @Test("a language name reads the same through either separator, keeps a script, and is absent for no language")
    func languageNames() {
        for code in ["zh-Hans", "zh-Hant", "sr-Latn", "en-US", "pt-BR", "eng", "jpn"] {
            #expect(TrackDisplay.languageName(code.replacingOccurrences(of: "-", with: "_")) == TrackDisplay.languageName(code), "\(code)")
            #expect(TrackDisplay.languageName(code) != nil, "\(code)")
        }
        #expect(TrackDisplay.languageName("zh-Hans") != TrackDisplay.languageName("zh-Hant"))
        #expect(TrackDisplay.languageName("zh-Hans") != TrackDisplay.languageName("zh"))
        #expect(TrackDisplay.languageName("en-US") == TrackDisplay.languageName("en"))
        for none in ["und", "UND", "mis", "zxx", "Zxx", "", nil] as [String?] {
            #expect(TrackDisplay.languageName(none) == nil, "\(String(describing: none))")
        }
    }
}
