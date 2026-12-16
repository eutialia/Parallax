import ParallaxCore
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import ParallaxFileBrowse
import Testing

/// The videos around the one playing, at `[PlaylistEntry].neighbours(of:)`.
@Suite("Playback list properties")
struct PlaybackListProperties {
    private static let cases = 300

    private static func video(_ number: Int) -> PlayerViewModel.PlaylistEntry {
        .video(FileSource.item(from: FileEntry(name: "\(number).mkv", isDirectory: false, size: 1, modifiedAt: nil),
                               share: "Media", in: ""))
    }

    @Test("previous and next are the playing item's neighbours in the list, and nil at its ends")
    func neighbours() {
        var random = SeededGenerator(seed: 0x6E_6578)
        for _ in 0..<Self.cases {
            let list = (0..<Int.random(in: 0...5, using: &random)).map(Self.video)
            let playing = Int.random(in: 0...list.count, using: &random)
            let found = list.neighbours(of: Self.video(playing).id)
            if playing < list.count {
                #expect(found.previous == (playing > 0 ? list[playing - 1] : nil), "\(playing) of \(list.count)")
                #expect(found.next == (playing < list.count - 1 ? list[playing + 1] : nil), "\(playing) of \(list.count)")
            } else {
                #expect(found.previous == nil && found.next == nil, "missing from \(list.count)")
            }
        }
    }
}
