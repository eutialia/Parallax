import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import ParallaxPlayback
import Testing

/// The row each track menu opens on, and on tvOS focuses, over generated track lists and picks.
@Suite("Player menu opening row")
struct PlayerMenuProperties {
    private static let cases = 500

    private static func id(_ random: inout SeededGenerator) -> TrackID {
        let index = Int.random(in: 0..<10, using: &random)
        return Bool.random(using: &random) ? .jellyfinStream(index) : .avKitOption(index)
    }

    private static func ids(_ random: inout SeededGenerator) -> [TrackID] {
        Array(Set((0..<Int.random(in: 0...6, using: &random)).map { _ in id(&random) }))
    }

    /// A listed track, an unlisted one, or none.
    private static func pick(from ids: [TrackID], _ random: inout SeededGenerator) -> TrackID? {
        switch Int.random(in: 0..<3, using: &random) {
        case 0: nil
        case 1: ids.randomElement(using: &random)
        default: id(&random)
        }
    }

    @Test("the audio menu opens on the playing track when it lists it, else its first; focus lands on the same pick among the tracks this device can decode")
    func audioOpensOnThePlayingTrack() {
        var random = SeededGenerator(seed: 0xA0D1)
        for run in 0..<Self.cases {
            let tracks = Self.ids(&random).map {
                AudioTrack(id: $0, displayName: "Track", languageCode: "en", isUnsupported: Bool.random(using: &random))
            }
            let selected = Self.pick(from: tracks.map(\.id), &random)

            let menu = PlayerMenu.audio(tracks, selected: selected)

            let decodable = tracks.filter { !$0.isUnsupported }
            let leading = tracks.first { $0.id == selected } ?? tracks.first
            let focus = decodable.first { $0.id == selected } ?? decodable.first
            #expect(menu.leadingRowID == leading.map { .track($0.id) }, "run \(run)")
            #expect(menu.focusRowID == focus.map { .track($0.id) }, "run \(run)")
            #expect(menu.rows.map(\.isEnabled) == tracks.map { !$0.isUnsupported }, "run \(run)")
        }
    }

    @Test("the subtitle menu opens and focuses on the selected track when it lists it, else on Off, its first row")
    func subtitlesOpenOnTheSelectedTrackOrOff() {
        var random = SeededGenerator(seed: 0x6F_6666)
        for run in 0..<Self.cases {
            let ids = Self.ids(&random)
            let tracks = ids.map { SubtitleTrack(id: $0, displayName: "Track", languageCode: "eng", isForced: false) }
            let selected = Self.pick(from: ids, &random)

            let menu = PlayerMenu.subtitles(tracks, selected: selected, loading: nil)

            let listed = selected.flatMap { ids.contains($0) ? PlayerMenuRow.ID.track($0) : nil }
            #expect(menu.rows.first?.id == .subtitlesOff, "run \(run)")
            #expect(menu.leadingRowID == listed ?? .subtitlesOff, "run \(run)")
            #expect(menu.focusRowID == menu.leadingRowID, "run \(run)")
        }
    }

    @Test("the speed menu opens on the playing speed when it offers it, else on its first")
    func speedOpensOnThePlayingRate() {
        var random = SeededGenerator(seed: 0x5BEED)
        let offered = PlayerViewModel.playbackRates
        for run in 0..<Self.cases {
            let rate = Bool.random(using: &random)
                ? offered.randomElement(using: &random)!
                : [0.6, 3, 1.1].randomElement(using: &random)!

            let menu = PlayerMenu.speed(offered, selected: rate)

            let expected = offered.contains(rate) ? rate : offered[0]
            #expect(menu.leadingRowID == .rate(Double(expected)), "run \(run): \(rate)")
            #expect(menu.rows.filter(\.isSelected).count == (offered.contains(rate) ? 1 : 0), "run \(run)")
        }
    }

    @Test("the chapter menu opens on the chapter the playhead is in, else its first")
    func chaptersOpenOnTheCurrentChapter() {
        var random = SeededGenerator(seed: 0xC4A9)
        for run in 0..<Self.cases {
            let chapters = (0..<Int.random(in: 0...8, using: &random)).map {
                Chapter(index: $0, name: nil, start: .seconds($0 * 300))
            }
            let current = Bool.random(using: &random) ? chapters.randomElement(using: &random)?.id : nil

            let menu = PlayerMenu.chapters(chapters, current: current)

            let expected = current ?? chapters.first?.id
            #expect(menu.leadingRowID == expected.map(PlayerMenuRow.ID.chapter), "run \(run)")
            #expect(Set(menu.rows.map(\.id)).count == chapters.count, "run \(run)")
        }
    }
}
