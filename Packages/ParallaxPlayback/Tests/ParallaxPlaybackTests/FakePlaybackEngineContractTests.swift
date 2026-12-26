import CoreMedia
import Foundation
import Testing
import ParallaxPlaybackTestSupport
import ParallaxCore
import ParallaxPlayback

/// The double every scenario drives runs the same stream contract the real engines pass.
@Suite("FakePlaybackEngine — PlaybackEngine stream contract", .timeLimit(.minutes(1)))
@MainActor
struct FakePlaybackEngineContractTests {
    private func makeEngine() -> FakePlaybackEngine {
        FakePlaybackEngine()
    }

    @Test("the state stream is pre-seeded with .idle")
    func emitsIdleFirst() async {
        await PlaybackEngineContract.emitsIdleFirst(makeEngine())
    }

    @Test("teardown finishes the state stream so consumers' for-await loops end")
    func teardownFinishesStream() async {
        await PlaybackEngineContract.teardownFinishesStream(makeEngine())
    }

    @Test("a load goes through the same states, a seek lands the same way while playing and while paused and does nothing before a load, load throws the same errors, subtitle options are numbered the same, it reports the same of itself, and a file comes ready with the same chapters and audio details",
          arguments: PlaybackEngineClause.allCases)
    func matchesTheOtherEngine(clause: PlaybackEngineClause) async throws {
        try await PlaybackEngineContract.holds(clause) { FakeStage() }
    }
}

/// The fake has no media, so its stage publishes what `AVKitEngine` publishes for the same
/// stream: `AVKitStage` serves the real one.
@MainActor
final class FakeStage: PlaybackEngineStage {
    private let fake = FakePlaybackEngine()
    var engine: any PlaybackEngine { fake }
    private static let subtitled = URL(string: "https://example.com/subtitled/master.m3u8")!
    private static let chaptered = URL(string: "https://example.com/chapter-track.mp4")!

    init() { fake.landsSeeks = true }

    func subtitledStream() -> PlayableAsset { .fixture(url: Self.subtitled) }
    func chapteredFile() -> PlayableAsset { PlayableAsset(url: Self.chaptered, startTime: nil, listsChapterTrack: true) }
    func unplayableStream() -> PlayableAsset { .fixture(url: URL(string: "https://example.com/not-a-stream.m3u8")!) }

    func mediaActs(on asset: PlayableAsset) async throws {
        if asset.url == Self.chaptered {
            fake.push(.ready(
                duration: CMTime(seconds: 4, preferredTimescale: 600),
                tracks: TrackInventory(audio: [
                    AudioTrack(id: .avKitOption(0), displayName: "English", languageCode: "en", detailLabel: "AAC · Mono"),
                    AudioTrack(id: .avKitOption(1), displayName: "Japanese", languageCode: "ja", detailLabel: "Dolby Digital · 5.1"),
                ], subtitles: [], selectedAudioID: .avKitOption(0), playingAudioChannels: 1),
                chapters: asset.listsChapterTrack ? [
                    Chapter(index: 0, name: "Opening", start: .zero),
                    Chapter(index: 1, name: nil, start: .seconds(1)),
                    Chapter(index: 2, name: "Finale", start: .seconds(2)),
                ] : []))
            return
        }
        guard asset.url == Self.subtitled else {
            fake.push(.failed(.assetNotPlayable))
            return
        }
        let duration = CMTime(seconds: 8, preferredTimescale: 600)
        fake.push(.ready(duration: duration, tracks: .avKitSubtitles([
            LegibleRendition(displayName: "English", languageCode: "en"),
            LegibleRendition(displayName: "French", languageCode: "fr", isForcedOnly: true),
            LegibleRendition(displayName: "German", languageCode: "de"),
        ])))
        fake.push(.playing(position: .zero, duration: duration, buffered: nil, provenance: .observed))
        fake.reports(PlaybackDebugInfo(
            presentationWidth: 320, presentationHeight: 180, playheadSeconds: 0, loadedRanges: ["0.0–8.0"],
            itemStatus: "ready", legibleOptions: ["English", "French Forced", "German"]))
    }

    func holdLoads() { fake.hold(.load) }
    func releaseLoads() { fake.release(.load) }
    var parkedLoads: Int { fake.parkedCount(.load) }
    func tearDown() async { await fake.teardown() }
}
