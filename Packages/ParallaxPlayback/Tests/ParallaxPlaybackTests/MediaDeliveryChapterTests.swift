import Foundation
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxPlayback

/// The chapters a delivery reads out of a file.
@Suite("MediaDelivery — the chapters of a file", .timeLimit(.minutes(1)))
struct MediaDeliveryChapterTests {
    /// A device that plays AAC alone, so an MP4 with AC-3 goes through the bridge.
    private static let aacOnly = AVPlayerSupport(
        containers: [.mp4, .mov, .hls], videoCodecs: Set(VideoCodec.allCases), audioCodecs: [.aac],
        decodesH264High10: true)

    private func chapters(
        of file: String, support: AVPlayerSupport = BridgeFixture.everyDecoder, bridged: Bool = true
    ) async throws -> [Chapter] {
        let delivered = try await DeliveredFile.start(file, support: support)
        let facts = delivered.delivery.facts
        let chapters = delivered.delivery.chapters
        await delivered.stop()
        #expect((facts.bridgedBecause != nil) == bridged, "\(file) was \(bridged ? "not " : "")bridged")
        return chapters
    }

    /// The ASF file's first picture shows 43 ms in, so its chapters start that much sooner.
    @Test("an MKV, a bridged MP4 and an ASF file with markers each give their chapters in order, a chapter with no title unnamed",
          .tags(.needsVideoEncoder), arguments: [("chaptered", 0), ("chaptered-ac3.mp4", 0), ("chaptered.asf", 43)])
    func bridgedContainersGiveTheirChapters(file: String, firstPicture: Int) async throws {
        let chapters = try await chapters(of: file, support: Self.aacOnly)
        #expect(chapters == [
            Chapter(index: 0, name: "Opening", start: .zero),
            Chapter(index: 1, name: nil, start: .milliseconds(1000 - firstPicture)),
            Chapter(index: 2, name: "Finale", start: .milliseconds(2000 - firstPicture)),
        ])
    }

    @Test("the chapters of a bridged file start where the player's clock puts them: in a file whose first picture shows at ten minutes, the chapter stored at 10:02 starts at two seconds, and the chapter playing at the first picture starts at zero")
    func chaptersAreTimedFromTheFirstPicture() async throws {
        #expect(try await chapters(of: "chaptered-late-start") == [
            Chapter(index: 0, name: "Middle", start: .zero),
            Chapter(index: 1, name: "Finale", start: .seconds(2)),
        ])
    }

    @Test("an MP4 that AVPlayer opens itself gives the chapters of its chapter list, and none of a chapter track")
    func servedMP4GivesItsChapterList() async throws {
        #expect(try await chapters(of: "chapter-list.mp4", bridged: false) == [
            Chapter(index: 0, name: "Opening", start: .zero),
            Chapter(index: 1, name: nil, start: .seconds(1)),
            Chapter(index: 2, name: "Finale", start: .seconds(2)),
        ])
        #expect(try await chapters(of: "chapter-track.mp4", bridged: false).isEmpty)
    }

    @Test("a bridged file with no chapters gives none")
    func fileWithoutChapters() async throws {
        #expect(try await chapters(of: "h264-ffmpeg").isEmpty)
    }
}
