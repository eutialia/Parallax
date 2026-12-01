import CoreMedia
import MediaPlayer
import Parallax
import ParallaxFeatures
import Testing

/// The lock-screen controller `AppEnvironment.live()` makes for the player, read back from the
/// real `MPNowPlayingInfoCenter`. The info center is one per process, so the cases run in turn.
@Suite("The live lock screen", .serialized)
@MainActor
struct LiveNowPlayingTests {
    private var published: [String: Any]? { MPNowPlayingInfoCenter.default().nowPlayingInfo }

    private func seconds(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 600) }

    @Test("playing at 1.5×, the lock screen shows the title, the position and the length, and counts at 1.5×")
    func playingAtASpeed() throws {
        let nowPlaying = AppEnvironment.live().makeNowPlaying()
        nowPlaying.update(position: seconds(60), duration: seconds(7200), rate: 1.5, defaultRate: 1.5, title: "Sintel")

        let info = try #require(published)
        #expect(info[MPMediaItemPropertyTitle] as? String == "Sintel")
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 60)
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? Double == 7200)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.5)
        #expect(info[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.5)
    }

    @Test("paused, the lock screen's clock stops, and resuming from it would count at the picked speed")
    func paused() throws {
        let nowPlaying = AppEnvironment.live().makeNowPlaying()
        nowPlaying.update(position: seconds(120), duration: seconds(7200), rate: 0, defaultRate: 1.5, title: "Sintel")

        let info = try #require(published)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 120)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        #expect(info[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.5)
    }

    @Test("a file whose length and position are not known yet shows zero, not an unreadable number")
    func unknownTimes() throws {
        let nowPlaying = AppEnvironment.live().makeNowPlaying()
        nowPlaying.update(position: .invalid, duration: .indefinite, rate: 0, defaultRate: 1, title: "Sintel.mkv")

        let info = try #require(published)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 0)
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? Double == 0)
    }

    @Test("closing the player, or dropping its controller, takes the item off the lock screen")
    func teardown() {
        let closed = AppEnvironment.live().makeNowPlaying()
        closed.update(position: seconds(60), duration: seconds(7200), rate: 1, defaultRate: 1, title: "Sintel")
        closed.clear()
        #expect(published == nil)

        var dropped: (any NowPlayingUpdating)? = AppEnvironment.live().makeNowPlaying()
        dropped?.update(position: seconds(60), duration: seconds(7200), rate: 1, defaultRate: 1, title: "Sintel")
        #expect(published != nil)
        dropped = nil
        #expect(published == nil)
    }
}
