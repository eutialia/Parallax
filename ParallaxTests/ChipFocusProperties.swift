import CoreGraphics
import ParallaxFeatures
import Testing
@testable import Parallax

/// Moving focus off the tvOS scrubber (up to the chip row or down to the tabs) lands on the
/// control nearest the playhead dot, where the user is already looking, rather than the focus
/// engine's geometric pick.
@Suite("The control under the playhead")
@MainActor
struct ChipFocusProperties {
    private static let kinds: [PlayerTrackMenuKind] = [.audio, .subtitles, .speed]

    /// Control rows as the HUD measures them, in row order: every subset of the three chips, laid
    /// out left to right with the widths their labels give, and one row whose controls share a centre.
    private static let rows: [[(key: PlayerTrackMenuKind, frame: CGRect)]] = {
        let widths: [CGFloat] = [220, 260, 120]
        let subsets = (0..<(1 << kinds.count)).map { mask in kinds.indices.filter { mask & (1 << $0) != 0 } }
        let laidOut = subsets.map { indices in
            indices.enumerated().map { slot, index in
                (key: kinds[index], frame: CGRect(x: 200 + CGFloat(slot) * 300, y: 980, width: widths[index], height: 64))
            }
        }
        let stacked = kinds.map { (key: $0, frame: CGRect(x: 800, y: 980, width: 120, height: 64)) }
        return laidOut + [stacked]
    }()

    @Test("the pick is the first control in the row no other control's centre is closer to the playhead than, and there is none only when nothing is measured")
    func picksTheNearestControl() {
        let playheads: [CGFloat] = [-100, 0, 1920, 2100] + stride(from: 0, through: 1920, by: 5).map { CGFloat($0) }
        for row in Self.rows {
            for x in playheads {
                let pick = PlayerControlsView.nearest(playheadX: x, in: row)
                let nearest = row.map { abs($0.frame.midX - x) }.min()
                let first = row.first { abs($0.frame.midX - x) == nearest }?.key
                #expect(pick == first, "\(row.map(\.key)) at \(x) picked \(String(describing: pick))")
            }
        }
    }
}
