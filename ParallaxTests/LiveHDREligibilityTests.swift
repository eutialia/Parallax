import AVFoundation
import Parallax
import ParallaxFeatures
import Testing

/// The HDR eligibility relay `AppEnvironment.live()` hands `AppModel`, which rebuilds the
/// playback profile on each change. The device's report is the one thing faked: the case posts
/// the system's notification until the relay, which subscribes on its own task, passes one on.
@Suite("The live HDR eligibility relay")
struct LiveHDREligibilityTests {
    @Test("the system saying HDR eligibility changed reaches the app", .timeLimit(.minutes(1)))
    func relaysTheSystemNotification() async {
        let changes = await AppEnvironment.live().hdrEligibilityChanges()

        let relayed = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in changes { return true }
                return false
            }
            group.addTask {
                while !Task.isCancelled {
                    NotificationCenter.default.post(name: AVPlayer.eligibleForHDRPlaybackDidChangeNotification, object: nil)
                    try? await Task.sleep(for: .milliseconds(20))
                }
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(relayed)
    }
}
