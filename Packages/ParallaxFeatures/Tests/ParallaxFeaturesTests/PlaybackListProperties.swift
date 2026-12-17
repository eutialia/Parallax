import ParallaxCore
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import ParallaxFileBrowse
import Testing

/// The videos around the one playing, at `[PlaylistEntry].neighbours(of:)`, and the share list
/// keeping the playing film when its file leaves the folder, at `[Item].keeping(_:placedAsIn:)`.
@Suite("Playback list properties")
struct PlaybackListProperties {
    private static let cases = 300

    private static func video(_ number: Int) -> PlayerViewModel.PlaylistEntry {
        .video(item(number))
    }

    private static func item(_ number: Int) -> Item {
        FileSource.item(from: FileEntry(name: "\(number).mkv", isDirectory: false, size: 1, modifiedAt: nil),
                        share: "Media", in: "")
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

    @Test("the playing film stays in the list once: where the listing has it, else right after the nearest film before it that is still listed")
    func keepingThePlayingFilm() {
        var random = SeededGenerator(seed: 0x6B_6565)
        for _ in 0..<Self.cases {
            let earlier = Array((0..<8).shuffled(using: &random).prefix(Int.random(in: 1...6, using: &random)))
            let playing = earlier[Int.random(in: 0..<earlier.count, using: &random)]
            let kept = earlier.filter { _ in Bool.random(using: &random) }
            let added = (8..<11).filter { _ in Bool.random(using: &random) }
            let listed = (kept + added).shuffled(using: &random).map(Self.item)
            let context = "\(playing) from \(earlier) into \(listed.map(\.displayTitle))"

            let result = listed.keeping(Self.item(playing), placedAsIn: earlier.map(Self.item))

            #expect(result.filter { $0.id == Self.item(playing).id }.count == 1, "\(context)")
            guard !listed.contains(where: { $0.id == Self.item(playing).id }) else {
                #expect(result == listed, "\(context)")
                continue
            }
            #expect(result.filter { $0.id != Self.item(playing).id } == listed, "\(context)")
            let anchor = earlier.prefix { $0 != playing }.last { number in kept.contains(number) }
            let at = result.firstIndex { $0.id == Self.item(playing).id }!
            #expect((at > 0 ? result[at - 1].id : nil) == anchor.map { Self.item($0).id }, "\(context)")
        }
    }
}
