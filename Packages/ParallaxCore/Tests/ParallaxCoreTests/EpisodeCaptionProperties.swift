import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

/// The captions under an episode's tile. Each degrades as its parts go missing and never leaves a
/// dangling separator, so every property reads a caption back into its parts.
@Suite("What an episode's captions say as their parts go missing")
struct EpisodeCaptionProperties {
    private static let runs = 500

    private static func parts(_ caption: String?) -> [String] {
        caption.map { $0.components(separatedBy: " · ") } ?? []
    }

    @Test("the index caption is S and E when both are known, E alone without a season, and nothing without an episode number")
    func indexCaption() throws {
        var random = SeededGenerator(seed: 0x1DC)
        for _ in 0..<Self.runs {
            let episode = Gen.episode(&random)
            guard let caption = episode.indexCaption else {
                #expect(episode.indexNumber == nil)
                continue
            }
            let match = try #require(caption.wholeMatch(of: /(?:S(\d+) · )?E(\d+)/), "\(caption)")
            #expect(match.output.1.flatMap { Int($0) } == episode.parentIndexNumber, "\(caption)")
            #expect(Int(match.output.2) == episode.indexNumber, "\(caption)")
        }
    }

    /// Index first, so a tight row's tail truncation eats the show name, never the episode.
    @Test("the cross-series caption is the index, then the series name, with nothing empty between dots")
    func seriesContextCaption() {
        var random = SeededGenerator(seed: 0x5E7C)
        for _ in 0..<Self.runs {
            let episode = Gen.episode(&random)
            let known = [episode.indexCaption, episode.seriesName].compactMap(\.self).filter { !$0.isEmpty }
            let caption = episode.seriesContextCaption
            #expect(caption == (known.isEmpty ? nil : known.joined(separator: " · ")), "\(String(describing: caption))")
            #expect(Self.parts(caption).allSatisfy { !$0.isEmpty }, "\(String(describing: caption))")
        }
    }

    /// The one surface where the season is already context, so it numbers the episode like a list.
    @Test("a season row's title is the number, a dot and the name; the bare name without a number; E and the number without a name")
    func indexedNameCaption() {
        var random = SeededGenerator(seed: 0x1D7A)
        for _ in 0..<Self.runs {
            let episode = Gen.episode(&random)
            let caption = episode.indexedNameCaption
            switch (episode.indexNumber, episode.name.isEmpty) {
            case (nil, _): #expect(caption == episode.name)
            case (let index?, true): #expect(caption == "E\(index)")
            case (let index?, false): #expect(caption == "\(index). \(episode.name)")
            }
        }
    }

    /// A played episode never reports time left, even when the server kept a stale position:
    /// that would contradict the watched check the same tile draws.
    @Test("the time caption is the minutes left while in progress, else the whole minutes of runtime, each only when asked for")
    func timeCaption() throws {
        var random = SeededGenerator(seed: 0x71AE)
        for _ in 0..<Self.runs {
            let episode = Gen.episode(&random)
            let showLeft = Bool.random(using: &random), showLength = Bool.random(using: &random)
            let caption = episode.timeCaption(showTimeRemaining: showLeft, showRuntimeLength: showLength)
            let wholeMinutes = episode.runtime.map { Int($0.components.seconds / 60) }.flatMap { $0 > 0 ? $0 : nil }
            let expected: (minutes: Int?, left: Bool) =
                if showLeft, !episode.userData.played, episode.userData.playbackPositionTicks > 0 {
                    (episode.userData.remainingMinutes(runtime: episode.runtime), true)
                } else {
                    (showLength ? wholeMinutes : nil, false)
                }
            guard let caption else {
                #expect(expected.minutes == nil, "\(episode.runtime as Any), \(episode.userData)")
                continue
            }
            let match = try #require(caption.wholeMatch(of: /(\d+) min( left)?/), "\(caption)")
            #expect(Int(match.output.1) == expected.minutes && (match.output.2 != nil) == expected.left, "\(caption)")
        }
    }

    @Test("the shelf footer is the index caption, then the time caption, and nothing when neither is known")
    func shelfFooterCaption() {
        var random = SeededGenerator(seed: 0xF007)
        for _ in 0..<Self.runs {
            let episode = Gen.episode(&random)
            let showLeft = Bool.random(using: &random), showLength = Bool.random(using: &random)
            let footer = episode.shelfFooterCaption(showTimeRemaining: showLeft, showRuntimeLength: showLength)
            let time = episode.timeCaption(showTimeRemaining: showLeft, showRuntimeLength: showLength)
            let known = [episode.indexCaption, time].compactMap(\.self)
            #expect(footer == (known.isEmpty ? nil : known.joined(separator: " · ")), "\(String(describing: footer))")
            #expect(Self.parts(footer).allSatisfy { !$0.isEmpty }, "\(String(describing: footer))")
        }
    }

    @Test("a shelf bar shows how far a started, unwatched episode is, and nothing once it is watched")
    func shelfPlaybackProgress() {
        var random = SeededGenerator(seed: 0xBA25)
        for _ in 0..<Self.runs {
            let episode = Gen.episode(&random)
            let expected = episode.userData.played ? nil : episode.userData.playedFraction(runtime: episode.runtime)
            #expect(episode.shelfPlaybackProgress == expected)
            if let progress = episode.shelfPlaybackProgress, let runtime = episode.runtime,
               episode.userData.playbackPositionTicks <= Gen.ticks(runtime) {
                #expect(progress > 0 && progress <= 1)
            }
        }
    }
}
