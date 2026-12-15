import CoreGraphics
import Testing
@testable import Parallax

@Suite("Player metrics")
@MainActor
struct PlayerMetricsProperties {
    /// Window widths from nothing past the widest screen, with both clamps and their near misses:
    /// 960 is where the floor lets go, 1920 the base, 1366 a 12.9" iPad.
    private static let widths: [CGFloat] =
        [0, 1, 959, 959.99, 960, 960.01, 1366, 1919.99, 1920, 1920.01, 2732, 7680]
        + stride(from: 0, through: 4000, by: 37).map { CGFloat($0) }

    /// The big-screen player is authored at a 1920 base and scaled to the window; a multitasking
    /// slice must not shrink controls past half size, and nothing grows past the base.
    @Test("the unit scale is the width over the 1920 base, held between one half and one, and never shrinks as the window grows")
    func unitScale() {
        var previous: CGFloat = 0
        for width in Self.widths.sorted() {
            let u = PlayerMetrics(width: width).u
            #expect(u >= 0.5 && u <= 1, "\(width)")
            #expect(u >= previous, "\(width)")
            previous = u
            if (960...1920).contains(width) {
                #expect(abs(u * 1920 - width) < 1e-9, "\(width)")
            }
        }
    }

    @Test("scrub preview size stays within clamped aspect ratio bounds and height budget for every device class")
    func scrubPreviewSize() {
        let metricsList: [PlayerMetrics] = [.phone, .tv, PlayerMetrics(width: 960), PlayerMetrics(width: 1366)]
        let aspects: [Double] = [-2, 0, .nan, .infinity, 0.1, 0.5, 9.0 / 16.0, 4.0 / 3.0, 16.0 / 9.0, 2.39, 2.5, 10.0]
        for metrics in metricsList {
            for aspect in aspects {
                let size = metrics.scrubPreviewSize(aspectRatio: aspect)
                #expect(size.height == metrics.scrubPreviewHeight)
                let actualAspect = Double(size.width / size.height)
                #expect(actualAspect >= PlayerMetrics.scrubPreviewAspectRange.lowerBound - 0.02)
                #expect(actualAspect <= PlayerMetrics.scrubPreviewAspectRange.upperBound + 0.02)
            }
        }
    }
}
