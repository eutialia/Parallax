import CoreMedia
import Foundation
import Observation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

extension AppWorld {
    /// The Now Playing the open player writes to.
    var nowPlaying: SpyNowPlaying { nowPlayings.built.last! }

    /// Asks the presenter to play `title` from `server`, as a tap on its poster does.
    func play(_ title: String, on server: FakeJellyfinServer) async throws {
        app.playback.play(ItemID(rawValue: server.itemID(of: title)), in: try await session(on: server))
    }

    /// The engine stopped on a paused frame at `position`.
    func streamPauses(at position: Duration, of duration: Duration) async throws {
        engine.push(.paused(position / .seconds(1), duration: .seconds(duration / .seconds(1))))
        try await engine.settle()
    }

    /// The engine ran out of buffer at `position` and waits for more.
    func streamBuffers(at position: Duration, of duration: Duration) async throws {
        engine.push(.buffering(position / .seconds(1), duration: .seconds(duration / .seconds(1))))
        try await engine.settle()
    }

    /// The stream took too long to open.
    func streamTimesOut() {
        engine.push(.failed(.loadTimedOut))
    }

    /// Waits for `task` to end, and ends the scenario at the caller's line when it is still
    /// running at `until`'s ceiling: a close or a replay that never finishes fails the case
    /// instead of hanging the run.
    func ends(_ task: Task<Void, Never>, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let finished = Finished()
        Task { await task.value; finished.flag = true }
        try await until({ () async in finished.flag }, sourceLocation: sourceLocation)
    }

    /// The touch player's controls for `player`, on screen for the rest of the scenario as the
    /// player surface puts them.
    func touchControls(for player: PlayerViewModel) -> PlayerTouchControls {
        let controls = app.makeTouchControls(for: player)
        mount { await controls.run() }
        return controls
    }

    /// The remote's controls for `player`, on screen for the rest of the scenario. The floor bar
    /// stays `AppWorld.landing` after a seek lands.
    func remoteControls(for player: PlayerViewModel) -> PlayerRemoteControls {
        let controls = app.makeRemoteControls(for: player, landing: Self.landing)
        mount { await controls.run() }
        return controls
    }

    static let landing = Duration.milliseconds(700)

    /// `closePlayer`, under the same ceiling.
    func closesPlayer(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await ends(dismissPlayer(), sourceLocation: sourceLocation)
    }
}

@MainActor
private final class Finished {
    var flag = false
}

/// The player the player view holds, apart from `AppWorld`, which is not observable.
@Observable
@MainActor
final class ShownPlayer {
    var player: PlayerViewModel?
}
