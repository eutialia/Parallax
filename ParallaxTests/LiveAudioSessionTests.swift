import AVFoundation
import Parallax
import ParallaxFeatures
import ParallaxPlayback
import Testing

/// The audio session `AppEnvironment.live()` hands the player, on the host's real one. Every
/// on-device playback starts by activating it, so a category the system refuses stops them all.
@Suite("The live audio session")
struct LiveAudioSessionTests {
    @Test("starting playback puts the session in movie playback, which the system accepts")
    func activates() async throws {
        let session = await AppEnvironment.live().audioSession

        try await session.activate()
        #expect(AVAudioSession.sharedInstance().category == .playback)
        #expect(AVAudioSession.sharedInstance().mode == .moviePlayback)

        await session.deactivate()
    }
}
