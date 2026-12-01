// No end reaches: a callback of an item a reload replaced, already queued when the reload lands.
import AVFoundation
import CoreMedia
import Foundation
import Testing
import ParallaxCoreTestSupport
import ParallaxPlaybackTestSupport
@testable import ParallaxPlayback

/// Which of the engine's item-scoped callbacks is being driven from a session the reload has
/// already replaced. Every one of them is live for seconds after a re-anchor arms: KVO and
/// notification blocks sit on the main run loop, the inventory load is only cancelled inside the
/// NEXT `load()`, and both watchdogs are timers with their own deadline.
enum SupersededCallback: String, CaseIterable, CustomTestStringConvertible {
    case statusKVO
    case endNotification
    case periodicTick
    case trackInventory
    case loadWatchdog
    case stallWatchdog

    var testDescription: String { rawValue }
}

/// A reload keeps the AVPlayer (so the surface holds its last frame) and swaps only the item,
/// which leaves every callback the OUTGOING media installed in flight. On a transcode re-anchor
/// the outgoing HLS playlist has been yanked out from under that item by then — the encode job is
/// killed before the replacement resolves — so what those callbacks run with is a failure, and a
/// `.failed` adopted as the live session's is the "Couldn't decode this file" scrim over a reload
/// that is buffering perfectly well.
///
/// The superseded session is captured and its callbacks delivered by hand. Everything around
/// them is the real engine.
// `.timeLimit`: each case drains a real AVFoundation stream until the new item is `.ready`.
@Suite("AVKitEngine — a superseded session publishes nothing", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct AVKitSupersededSessionTests {

    @Test("no callback of a superseded session reaches the stream",
          arguments: SupersededCallback.allCases)
    func supersededSessionPublishesNothing(callback: SupersededCallback) async throws {
        let engine = AVKitEngine(clock: TestClock())

        // Session A, driven to the state this callback needs. `.statusKVO` wants an item that
        // really failed — nothing here stubs `status`, AVFoundation owns it.
        let staleURL = callback == .statusKVO
            ? URL(fileURLWithPath: "/dev/null/not-a-movie.mp4")
            : try AVKitFixtures.tiny
        let stale = try await engine.load(.fixture(url: staleURL))
        try #require(await engine.firstBeat(where: \.isReadyOrFailed) != nil, "session A never settled")
        let staleItem = try #require(engine.avPlayer.currentItem)
        // The inventory load is spawned while the session is still live and only cancelled
        // inside the NEXT `load()` — seconds into a re-anchor. That is the race, so it starts
        // here rather than being driven after the boundary.
        if callback == .trackInventory {
            engine.handleStatusChange(staleItem, from: stale)
        }

        // Session B: the reload. Everything above is superseded from this line on.
        let live = try await engine.load(.fixture(url: AVKitFixtures.tiny))
        #expect(live != stale, "the reload never opened a new session")

        switch callback {
        case .statusKVO:
            engine.handleStatusChange(staleItem, from: stale)
        case .endNotification:
            engine.handleEnded(from: stale)
        case .periodicTick:
            engine.emitTimeUpdate(at: CMTime(seconds: 1, preferredTimescale: 600),
                                  of: staleItem, from: stale)
        case .trackInventory:
            // Already in flight, parked on these two loads. Joining them here puts its beat,
            // if the stamp let one through, ahead of the live `.ready` drained below.
            let staleAsset = try #require(staleItem.asset as? AVURLAsset)
            _ = try? await staleAsset.loadMediaSelectionGroup(for: .audible)
            _ = try? await staleAsset.loadMediaSelectionGroup(for: .legible)
        case .loadWatchdog:
            engine.handleLoadTimeout(from: stale)
        case .stallWatchdog:
            engine.handleStallTimeout(from: stale)
        }

        // The live session's own `.ready` is the sync point: `yield` is synchronous, so anything
        // a callback published is already ahead of it in the buffer.
        let liveReady = await engine.firstBeat { beat in
            #expect(beat.session != stale,
                    "a superseded \(callback.rawValue) beat reached the stream: \(beat.state)")
            if case .ready = beat.state, beat.session == live { return true }
            return false
        }
        #expect(liveReady != nil, "the reload never reached .ready")
        await engine.teardown()
        var iterator = engine.state.makeAsyncIterator()
        while let beat = await iterator.next() {
            #expect(beat.session != stale,
                    "a superseded \(callback.rawValue) beat reached the stream late: \(beat.state)")
        }
    }
}
