import ParallaxCore
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import ParallaxPlayback
import Testing

/// The audio menu of a file from a share, over generated engine rows and delivery facts.
@MainActor
@Suite("Audio menu of a file from a share")
struct FileAudioMenuProperties {
    private typealias Stream = DeliveryFacts.Stream

    private static let names = [
        "aac": "AAC", "ac3": "Dolby Digital", "dts": "DTS", "flac": "FLAC", "tta": "TTA", "truehd": "TrueHD",
    ]
    private static let codecs = names.keys.sorted()

    /// A bridged file's facts: a video stream, the delivered audio tracks in some order, then
    /// the left-out ones, as a delivery lists them.
    private static func facts(_ random: inout SeededGenerator) -> DeliveryFacts {
        let audio = (1...Int.random(in: 1...6, using: &random)).map { stream -> Stream in
            let handling: Stream.Handling = [.copied, .converted(to: "flac"), .leftOut].randomElement(using: &random)!
            let codec = codecs.randomElement(using: &random)!
            return Stream(kind: .audio, codec: codec, handling: handling, audio: Stream.Audio(
                stream: stream, title: [nil, "", " \n", "Commentary", "DD 5.1"].randomElement(using: &random)!,
                language: [nil, "eng", "jpn"].randomElement(using: &random)!, codec: codec,
                profile: codec == "dts" ? [nil, "DTS", "DTS-HD MA"].randomElement(using: &random)! : nil,
                channels: [nil, 1, 2, 6].randomElement(using: &random)!))
        }
        let video = Stream(kind: .video, codec: "h264", handling: .copied)
        return DeliveryFacts(
            bridgedBecause: .container(nil),
            streams: [video] + audio.filter { $0.handling != .leftOut }.shuffled(using: &random)
                + audio.filter { $0.handling == .leftOut })
    }

    /// The detail line a track reads, spelled out apart from the code that builds it.
    private static func detail(_ audio: Stream.Audio) -> String {
        let codec = audio.profile == "DTS-HD MA" ? "DTS-HD MA" : names[audio.codec]!
        let layout = audio.channels.map { [1: "Mono", 2: "Stereo", 6: "5.1"][$0]! }
        return [codec, layout].compactMap(\.self).joined(separator: " · ")
    }

    /// The name a track reads, spelled out apart from the code that builds it. "DD 5.1" says
    /// only what the track is made of.
    private static func name(_ audio: Stream.Audio) -> String? {
        let language = TrackDisplay.languageName(audio.language)
        return switch audio.title {
        case "Commentary": language.map { "\($0) — Commentary" } ?? "Commentary"
        case "DD 5.1": language ?? "DD 5.1"
        default: language
        }
    }

    private static func rows(_ count: Int, _ random: inout SeededGenerator) -> [AudioTrack] {
        (0..<count).map {
            AudioTrack(
                id: .avKitOption($0), displayName: ["English", "Japanese", "Audio \($0 + 1)"].randomElement(using: &random)!,
                languageCode: ["en", "ja", nil].randomElement(using: &random)!,
                detailLabel: [nil, "AAC · Stereo"].randomElement(using: &random)!)
        }
    }

    @Test("every engine row is kept in its order, every left-out track is listed once and cannot be picked, and each paired row reads its own track under its language and telling title, else the engine's name")
    func engineRowsAreKeptAndLeftOutTracksAdded() {
        var random = SeededGenerator(seed: 114)
        for run in 0..<2000 {
            let facts = Self.facts(&random)
            let delivered = facts.streams.filter { $0.audio != nil && $0.handling != .leftOut }
            let leftOut = facts.streams.filter { $0.handling == .leftOut }.compactMap(\.audio)
            let paired = Int.random(in: 0..<3, using: &random) > 0
            let engine = Self.rows(paired ? delivered.count : Int.random(in: 0...7, using: &random), &random)

            let menu = PlayerTrackMenus.fileAudioTracks(engineTracks: engine, delivery: facts)

            let kept = menu.filter { !$0.isUnsupported }
            #expect(kept.map(\.id) == engine.map(\.id), "run \(run)")
            #expect(menu.filter(\.isUnsupported).map(\.id) == leftOut.map { TrackID.fileStream($0.stream) }, "run \(run)")
            #expect(menu.filter(\.isUnsupported).allSatisfy { !$0.isTranscode }, "run \(run)")
            let inFileOrder = facts.streams.compactMap(\.audio).sorted { $0.stream < $1.stream }
            #expect(menu.filter(\.isUnsupported).map(\.displayName) == leftOut.map { audio in
                Self.name(audio) ?? "Audio \(inFileOrder.firstIndex(of: audio)! + 1)"
            }, "run \(run)")
            #expect(menu.filter(\.isUnsupported).map(\.detailLabel) == leftOut.map(Self.detail), "run \(run)")

            guard engine.count == delivered.count else {
                #expect(kept == engine, "run \(run)")
                continue
            }
            for (index, (row, stream)) in zip(kept, delivered).enumerated() {
                let audio = stream.audio!
                #expect(row.displayName == Self.name(audio) ?? engine[index].displayName, "run \(run)")
                #expect(row.detailLabel == Self.detail(audio), "run \(run)")
                #expect(row.isTranscode == (stream.handling == .converted(to: "flac")), "run \(run)")
                #expect(row.transcodeTarget == (row.isTranscode ? "FLAC" : nil), "run \(run)")
                #expect(row.transcodeChannels == (row.isTranscode ? audio.channels : nil), "run \(run)")
            }
            let places = menu.map { row in
                row.id.fileStreamIndex ?? delivered[kept.firstIndex(of: row)!].audio!.stream
            }
            let deliveredInFileOrder = delivered.compactMap(\.audio?.stream) == delivered.compactMap(\.audio?.stream).sorted()
            if deliveredInFileOrder { #expect(places == places.sorted(), "run \(run): \(places)") }
        }
    }

    @Test("a file the bridge did not touch keeps the engine's rows as they are")
    func servedFileKeepsTheEnginesRows() {
        var random = SeededGenerator(seed: 115)
        for _ in 0..<200 {
            let engine = Self.rows(Int.random(in: 0...5, using: &random), &random)
            let served = DeliveryFacts(bridgedBecause: nil, streams: [
                DeliveryFacts.Stream(kind: .video, codec: "h264", handling: .copied),
                DeliveryFacts.Stream(kind: .audio, codec: "aac", handling: .copied),
            ])
            #expect(PlayerTrackMenus.fileAudioTracks(engineTracks: engine, delivery: served) == engine)
            #expect(PlayerTrackMenus.fileAudioTracks(engineTracks: engine, delivery: nil) == engine)
        }
    }

    /// Jellyfin's rule, from its `GetNumAudioChannelsParam`, written as a table.
    @Test("a track of up to 5.1 is converted to a known channel count; a wider one to whatever the server made of another, and to no known count before that")
    func transcodeChannels() {
        let fixed: [Int: Int] = [1: 1, 2: 2, 3: 2, 4: 2, 5: 6, 6: 6]
        for source in -1...12 {
            for widest in [nil, 6, 8] as [Int?] {
                let expected = source <= 0 ? nil : fixed[source] ?? widest
                #expect(PlayerTrackMenus.transcodeChannels(of: source, widest: widest) == expected, "\(source) \(String(describing: widest))")
            }
        }
        #expect(PlayerTrackMenus.transcodeChannels(of: nil, widest: 6) == nil)
    }
}
