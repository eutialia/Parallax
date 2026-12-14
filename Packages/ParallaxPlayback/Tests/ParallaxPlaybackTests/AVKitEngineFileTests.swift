import AVFoundation
import Foundation
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport

/// What `AVKitEngine` reports of a file from a share when it comes ready, on real media: only
/// AVFoundation says what it lists a track as.
@Suite("AVKitEngine — a file's chapters and audio tracks", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct AVKitEngineFileTests {
    private func ready(_ engine: AVKitEngine, loading asset: PlayableAsset) async throws -> (tracks: TrackInventory, chapters: [Chapter]) {
        try await engine.load(asset)
        switch await engine.firstBeat(where: \.isReadyOrFailed)?.state {
        case .ready(_, let tracks, let chapters)?: return (tracks, chapters)
        case .failed(let error)?: throw error
        default:
            Issue.record("the engine never reached .ready")
            return (.empty, [])
        }
    }

    @Test("a file not asked for its chapter track comes ready with no chapters")
    func chapterTrackIsReadOnlyWhenAskedFor() async throws {
        let engine = AVKitEngine(clock: TestClock())
        let ready = try await ready(engine, loading: PlayableAsset(url: try AVKitFixtures.chapterTrack, startTime: nil))
        #expect(ready.chapters.isEmpty)
        #expect(ready.tracks.audio.count == 2)
        await engine.teardown()
    }

    /// The player pairs its audio rows with the delivery's tracks by place. The second and third
    /// tracks are both Japanese, and AVPlayer lists the second under its language, not its title.
    /// "AVPlayer offers every delivered audio track …" in `MediaDeliveryPlaybackTests` shows each
    /// option plays the playlist at its place.
    @Test("AVPlayer lists the audio tracks of a bridged file in the order the delivery lists them, and the engine reports the channel count of the one it plays")
    func bridgedAudioIsListedInTheDeliverysOrder() async throws {
        let delivered = try await DeliveredFile.start("four-audio-tracks")
        let engine = AVKitEngine(clock: TestClock())
        let ready = try await ready(engine, loading: PlayableAsset(url: delivered.delivery.url, startTime: nil))

        let audio = delivered.delivery.facts.streams.compactMap(\.audio)
        #expect(audio.map(\.title) == [nil, "Surround", nil, nil])
        #expect(ready.tracks.audio.map(\.displayName) == audio.map { TrackDisplay.languageName($0.language) })
        // The file marks "Surround" as its default, which tells the two Japanese tracks apart.
        #expect(ready.tracks.selectedAudioID == ready.tracks.audio[1].id)
        // A stream's asset lists no tracks; the count is the playing playlist's.
        #expect(ready.tracks.playingAudioChannels == audio[1].channels)
        await engine.teardown()
        await delivered.stop()
    }
}
