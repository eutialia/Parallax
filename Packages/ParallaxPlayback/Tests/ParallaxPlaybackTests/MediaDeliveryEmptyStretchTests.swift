import Foundation
import Testing
import ParallaxCore
import ParallaxPlayback

/// Files with stretches of zeros where an unfinished download never wrote. The fixture's are
/// from 5 s to 7 s and from 11 s to its last sample, with a keyframe every two seconds and 24
/// pictures a second: the first stretch ends a picture and a half past the keyframe at 8 s.
@Suite("Media delivery of a file with empty stretches", .timeLimit(.minutes(1)))
struct MediaDeliveryEmptyStretchTests {
    private static func stretchesFound(in file: DeliveredFile) async -> [EmptyStretch] {
        for await stretches in file.delivery.emptyStretches { return stretches }
        return []
    }

    private static let resumed = 8 + 1.5 / 24

    private static func isNear(_ time: Duration?, _ seconds: Double) -> Bool {
        time.map { abs($0 / .seconds(1) - seconds) < 0.001 } ?? false
    }

    @Test("a bridged file with zero-filled stretches serves every segment, and reports each stretch from its first empty picture into the second picture from the next keyframe that has data")
    func emptyStretchesAreServedAndReported() async throws {
        let file = try await DeliveredFile.start("numbered-h264-empty-stretches.mp4", support: MediaDeliveryContainerTests.device)
        let (reached, segments, stretches) = try await MediaDeliveryContainerTests.delivered(file) { file in
            // The segment from 4 s to 6 s reaches into the first stretch, and no read has
            // passed the stretch's other end.
            _ = try await file.bytes("v-1.m4s")
            let reached = await Self.stretchesFound(in: file)
            return (reached, try await MediaDeliveryContainerTests.segments("v", of: file), await Self.stretchesFound(in: file))
        }
        #expect(reached.count == 1 && Self.isNear(reached.first?.start, 5) && Self.isNear(reached.first?.end, Self.resumed), "\(reached)")
        // 24 pictures a second, and the first segment takes two keyframes.
        #expect(segments.map(\.count) == [96, 24, 0, 48, 24])
        #expect(stretches.count == 2, "\(stretches)")
        #expect(Self.isNear(stretches.first?.start, 5) && Self.isNear(stretches.first?.end, Self.resumed), "\(stretches)")
        #expect(Self.isNear(stretches.last?.start, 11) && stretches.last?.end == nil, "\(stretches)")
        // Stopped, the delivery finds no more: its stretches end with what it found.
        var afterStop: [[EmptyStretch]] = []
        for await found in file.delivery.emptyStretches { afterStop.append(found) }
        #expect(afterStop == [stretches])
    }

    @Test("a file with no empty pictures reports no stretch")
    func wholeFileReportsNoStretch() async throws {
        let file = try await DeliveredFile.start("numbered-h264-uneven-no-show-times.mp4", support: MediaDeliveryContainerTests.device)
        let (segments, stretches) = try await MediaDeliveryContainerTests.delivered(file) { file in
            (try await MediaDeliveryContainerTests.segments("v", of: file), await Self.stretchesFound(in: file))
        }
        #expect(segments.map(\.count) == [96, 48, 48, 48, 48])
        #expect(stretches.isEmpty, "\(stretches)")
    }

    @Test("AVPlayer plays through an empty stretch on the picture before it, then shows each source frame at its own time")
    @MainActor
    func avPlayerPlaysThroughAnEmptyStretch() async throws {
        let played = try await PlayedFile("numbered-h264-empty-stretches.mp4")
        // Seven seconds for four and a half of film: under the whole suite's load the seek
        // and the start take up to a second.
        let shown = await played.framesShown(from: 4, for: .seconds(7))
        let error = played.player.currentItem?.error
        await played.stop()

        #expect(shown.first?.number == 96, "\(shown)")
        // Picture 119 is stored after picture 120, inside the stretch. With it gone, 120 is
        // the last before the stretch and shows a picture early, where 119 would have.
        #expect(shown.filter { !$0.isTheSourceFrameForItsTime }.map(\.number) == [120], "\(shown)")
        #expect(shown.filter { (121..<192).contains($0.number) }.isEmpty, "\(shown)")
        // 8.5 s is frame 204.
        #expect(shown.contains { $0.number >= 204 }, "\(shown)")
        #expect(error == nil)
    }
}
