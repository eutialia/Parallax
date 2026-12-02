#if DEBUG
import Foundation
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import ParallaxPlayback
import Testing

/// The debug panel's wording over generated files, engine states and subtitle picks.
@Suite("Debug panel wording")
struct PlaybackDebugPanelProperties {
    private static let reasons: [Unplayable?] = [nil, .container(.mkv), .audioCodec(nil), .incompleteFile]
    private static let handlings: [DeliveryFacts.Stream.Handling] = [
        .copied, .converted(to: "flac"), .converted(to: "hevc"), .leftOut,
    ]

    private static let files: [DeliveryFacts] = {
        var random = SeededGenerator(seed: 0xDEB6_0001)
        return (0..<200).map { _ in
            DeliveryFacts(
                bridgedBecause: reasons.randomElement(using: &random) ?? nil,
                streams: (0..<Int.random(in: 0...5, using: &random)).map { index in
                    DeliveryFacts.Stream(
                        kind: index == 0 ? .video : .audio, codec: "codec\(index)",
                        handling: handlings.randomElement(using: &random) ?? .copied)
                })
        }
    }()

    @Test("a file reads as direct exactly when nothing forced the bridge; a bridged one names every conversion, counts what it left out, and gives the cause",
          arguments: files)
    func fileVerdict(facts: DeliveryFacts) {
        let panel = PlaybackDebugPanel(.init(source: .file(facts)))
        let converted = facts.streams.compactMap { stream -> String? in
            guard case .converted(let codec) = stream.handling else { return nil }
            return codec.uppercased()
        }
        let leftOut = facts.streams.count { $0.handling == .leftOut }

        #expect(panel.verdict.hasPrefix("Direct") == (facts.bridgedBecause == nil))
        #expect(panel.reason == facts.bridgedBecause?.description)
        if facts.bridgedBecause != nil {
            #expect(panel.verdict.hasPrefix("Bridged"))
            #expect(converted.allSatisfy { panel.verdict.contains("converted to \($0)") })
            #expect(panel.verdict.contains("nothing converted") == converted.isEmpty)
            #expect(panel.verdict.contains("\(leftOut) audio left out") == (leftOut > 0))
        }
        let streams = panel.sections.first { $0.title == "Streams" }?.rows ?? []
        #expect(streams.map(\.label) == facts.streams.map { $0.kind == .video ? "Video" : "Audio" })
        #expect(zip(streams, facts.streams).allSatisfy { $0.value.hasPrefix($1.codec + ", ") })
    }

    private static let states: [PlaybackDebugPanel.Inputs] = {
        var random = SeededGenerator(seed: 0xDEB6_0002)
        func maybe<T>(_ value: T) -> T? { Bool.random(using: &random) ? value : nil }
        return (0..<300).map { _ in
            let subtitle = maybe(SubtitleTrack(
                id: Bool.random(using: &random) ? .jellyfinStream(3) : .avKitOption(0),
                displayName: "English", languageCode: "eng", isForced: false,
                isBurnedIn: Bool.random(using: &random)))
            return PlaybackDebugPanel.Inputs(
                source: .file(maybe(DeliveryFacts(bridgedBecause: nil, streams: []))),
                startupMillis: maybe(Int.random(in: 0...9000, using: &random)),
                engine: PlaybackDebugInfo(
                    presentationWidth: maybe(1920), presentationHeight: maybe(1080),
                    bufferedSeconds: maybe(Double.random(in: 0...60, using: &random)),
                    legibleOptions: Bool.random(using: &random) ? ["English"] : [],
                    selectedLegible: maybe("English"),
                    stallCount: maybe(Int.random(in: 0...4, using: &random)),
                    errorLogTail: (0..<Int.random(in: 0...2, using: &random)).map { "error \($0)" }),
                bridge: maybe(BridgeActivity(
                    requests: Int.random(in: 0...500, using: &random), dropped: Int.random(in: 0...3, using: &random),
                    bytesServed: Int.random(in: 0...(4 << 30), using: &random),
                    bytesRead: Int.random(in: 0...(4 << 30), using: &random),
                    worstFirstByte: maybe(.milliseconds(120)), slowestConversion: maybe(2.5),
                    medianConversion: maybe(9), lowestHeadroom: maybe(900 << 20))),
                subtitle: subtitle,
                serverBurnsInSubtitle: Bool.random(using: &random),
                drawsSubtitlesItself: Bool.random(using: &random))
        }
    }()

    @Test("no section is empty, no row is blank, and rows are numbered in order", arguments: states)
    func sectionsHoldOnlyWhatIsKnown(inputs: PlaybackDebugPanel.Inputs) {
        let panel = PlaybackDebugPanel(inputs)

        #expect(Set(panel.sections.map(\.id)).count == panel.sections.count)
        for rows in panel.sections.map(\.rows) + [panel.engine] {
            #expect(rows.map(\.id) == Array(rows.indices))
            #expect(rows.allSatisfy { !$0.label.isEmpty && !$0.value.isEmpty })
        }
        #expect(panel.sections.allSatisfy { !$0.rows.isEmpty })
        #expect(panel.sections.contains { $0.title == "Bridge" } == (inputs.bridge != nil))
    }

    @Test("the problems are the subtitle that cannot show, then the engine's errors; a subtitle the app draws itself is never one",
          arguments: states)
    func problems(inputs: PlaybackDebugPanel.Inputs) {
        let panel = PlaybackDebugPanel(inputs)
        let unpainted = inputs.subtitle.map { $0.isBurnedIn && $0.id.jellyfinStreamIndex != nil } == true
            && !inputs.serverBurnsInSubtitle
        let hidden = inputs.subtitle != nil && !inputs.drawsSubtitlesItself
            && !inputs.engine.legibleOptions.isEmpty && inputs.engine.selectedLegible == nil
        let expected: [String] = if unpainted {
            ["A burned-in subtitle is selected and the server is not burning it in, so none shows"]
        } else if hidden {
            ["A subtitle is selected and AVPlayer shows none"]
        } else {
            []
        }

        #expect(panel.problems == expected + inputs.engine.errorLogTail)
    }

    @Test("a size reads in the largest unit it fills", arguments: [
        (0, "0 KB"), (1023, "0 KB"), (1 << 10, "1 KB"), ((1 << 20) - 1, "1023 KB"), (1 << 20, "1.0 MB"),
        (5 << 20, "5.0 MB"), (1 << 30, "1.00 GB"), (3 << 29, "1.50 GB"),
    ])
    func bytes(count: Int, reads: String) {
        #expect(PlaybackDebugPanel.bytes(count) == reads)
    }

    @Test("a rate reads in Mbps from one million bits a second, in kbps below", arguments: [
        (0.0, "0 kbps"), (640_000, "640 kbps"), (999_499, "999 kbps"), (1_000_000, "1.0 Mbps"), (61_500_000, "61.5 Mbps"),
    ])
    func bitrate(bitsPerSecond: Double, reads: String) {
        #expect(PlaybackDebugPanel.bitrate(bitsPerSecond) == reads)
    }
}
#endif
