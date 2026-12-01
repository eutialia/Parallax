import CoreGraphics
import ParallaxFeatures
import Testing
@testable import Parallax

/// Moving focus down from the tvOS scrubber lands on the chip nearest the playhead dot, where
/// the user is already looking, rather than the focus engine's pick at the screen's centre.
@Suite("The chip under the playhead")
@MainActor
struct ChipFocusProperties {
    private static let kinds: [PlayerTrackMenuKind] = [.audio, .subtitles, .speed, .chapters]

    /// Chip rows as the HUD measures them, in row order: every subset of the four chips, laid
    /// out left to right with the widths their labels give, and one row whose chips share a centre.
    private static let rows: [[(kind: PlayerTrackMenuKind, frame: CGRect)]] = {
        let widths: [CGFloat] = [220, 260, 120, 180]
        let subsets = (0..<(1 << kinds.count)).map { mask in kinds.indices.filter { mask & (1 << $0) != 0 } }
        let laidOut = subsets.map { indices in
            indices.enumerated().map { slot, index in
                (kind: kinds[index], frame: CGRect(x: 200 + CGFloat(slot) * 300, y: 980, width: widths[index], height: 56))
            }
        }
        let stacked = kinds.map { (kind: $0, frame: CGRect(x: 800, y: 980, width: 120, height: 56)) }
        return laidOut + [stacked]
    }()

    @Test("the pick is the first chip in the row no other chip's centre is closer to the playhead than, and there is none only when nothing is measured")
    func picksTheNearestChip() {
        let playheads: [CGFloat] = [-100, 0, 1920, 2100] + stride(from: 0, through: 1920, by: 5).map { CGFloat($0) }
        for row in Self.rows {
            for x in playheads {
                let pick = PlayerControlsView.chipNearest(playheadX: x, in: row)
                let nearest = row.map { abs($0.frame.midX - x) }.min()
                let first = row.first { abs($0.frame.midX - x) == nearest }?.kind
                #expect(pick == first, "\(row.map(\.kind)) at \(x) picked \(String(describing: pick))")
            }
        }
    }
}
