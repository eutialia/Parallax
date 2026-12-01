import Foundation
import JellyfinAPI
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxJellyfin

@Suite("What a running transcode is doing to each stream")
struct TranscodeDeliveryProperties {
    /// A session carries no play-session id, so the job is this device's first transcoding
    /// session. A flag the server left out never reads as a copy: the debug overlay would claim a
    /// remux that is not happening.
    @Test("the delivery is this device's first transcoding session, with codecs and reasons kept and an unreported flag read as re-encoding")
    func delivery() {
        var random = SeededGenerator(seed: 0x7DE1)
        for _ in 0..<2_000 {
            let sessions = Gen.sessions(&random)
            let ours = sessions.first { $0.deviceID == "dev-1" && $0.transcodingInfo != nil }?.transcodingInfo
            #expect(DefaultJellyfinPlaybackClient.delivery(fromSessions: sessions, deviceID: "dev-1") == ours.map { info in
                TranscodeDelivery(
                    isVideoDirect: info.isVideoDirect == true, isAudioDirect: info.isAudioDirect == true,
                    videoCodec: info.videoCodec, audioCodec: info.audioCodec,
                    transcodeReasons: (info.transcodeReasons ?? []).map(\.rawValue)
                )
            })
        }
    }
}
