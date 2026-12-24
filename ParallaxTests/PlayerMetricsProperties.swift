import ParallaxFeatures
import ParallaxPlayback
import SwiftUI
import Testing
@testable import Parallax

@Suite("Player metrics")
@MainActor
struct PlayerMetricsProperties {
    /// Window widths from nothing past the widest screen, with both clamps and their near misses:
    /// 1248 (`0.65 × 1920`) is where the iPad floor lets go, 1920 the base, 1366 a 13" iPad.
    private static let widths: [CGFloat] =
        [0, 1, 960, 1180, 1247, 1247.99, 1248, 1248.01, 1366, 1919.99, 1920, 1920.01, 2732, 7680]
        + stride(from: 0, through: 4000, by: 37).map { CGFloat($0) }

    /// The big-screen player is authored at a 1920 base and scaled to the window; a multitasking
    /// slice or 11" iPad stays at or above `padMinScale`, and nothing grows past the base.
    @Test("the unit scale is the width over the 1920 base, held between padMinScale and one, and never shrinks as the window grows")
    func unitScale() {
        let floorWidth = PlayerMetrics.padMinScale * 1920
        var previous: CGFloat = 0
        for width in Self.widths.sorted() {
            let u = PlayerMetrics(width: width).u
            #expect(u >= PlayerMetrics.padMinScale && u <= 1, "\(width)")
            #expect(u >= previous, "\(width)")
            previous = u
            if (floorWidth...1920).contains(width) {
                #expect(abs(u * 1920 - width) < 1e-9, "\(width)")
            }
        }
    }

    @Test("bottom stack spacing is symmetric around the bar, clears 44pt touch slop, and clears the segment prompt on every device")
    func bottomStackAndPromptInvariants() {
        let all: [PlayerMetrics] = [.phone, PlayerMetrics(width: 960), PlayerMetrics(width: 1180), PlayerMetrics(width: 1366), .tv]
        for m in all {
            #expect(m.barTabGap == m.chipBarGap)
            #expect(m.scrubberBottom == m.tabRowBottom + m.tabHeight + m.barTabGap)
            #expect(m.segmentPromptBottom > m.chipsBottom + m.chipHeight)
            #expect(m.splitPillSegment >= PlayerMetrics.tapTarget)
            if m.deviceClass != .tv {
                let chipSlop = max(0, (PlayerMetrics.tapTarget - m.chipHeight) / 2)
                #expect(m.chipBarGap > chipSlop)
                #expect(m.barTabGap > chipSlop)
            }
        }
        // Apple TV clears the 23pt HIG text floor and the 40pt focus-safe inter-card floor.
        #expect(PlayerMetrics.tv.labelSize >= 23)
        #expect(PlayerMetrics.tv.shelfCardGap >= 40)
        #expect(PlayerMetrics.tv.tabShelfGap < PlayerMetrics.tv.shelfCardGap)

        // Monotonic control progression across iPhone → iPad 11" → iPad 13" → Apple TV.
        let ladder: [PlayerMetrics] = [.phone, PlayerMetrics(width: 1180), PlayerMetrics(width: 1366), .tv]
        for (smaller, larger) in zip(ladder, ladder.dropFirst()) {
            #expect(smaller.closeSize <= larger.closeSize)
            #expect(smaller.chipHeight <= larger.chipHeight)
            #expect(smaller.labelSize <= larger.labelSize)
            #expect(smaller.transportPlay <= larger.transportPlay)
            #expect(smaller.transportSkip <= larger.transportSkip)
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

    @Test("content-adaptive menu width respects min, chip, footnote floor, and max/available ceiling")
    func menuWidthClamp() {
        let naturals: [CGFloat] = [0, 80, 120, 180, 260, 420, 900]
        let chips: [CGFloat] = [34, 64, 150, 320]
        let availableWidths: [CGFloat] = [200, 340, 1000]
        for natural in naturals {
            for chip in chips {
                for hasFootnotes in [false, true] {
                    for available in availableWidths {
                        let width = TrackMenuPanelWidth.clamped(
                            natural: natural,
                            chipWidth: chip,
                            hasFootnotes: hasFootnotes,
                            minWidth: 116,
                            footnoteMinWidth: 240,
                            maxWidth: 300,
                            availableWidth: available
                        )
                        let ceiling = min(CGFloat(300), max(available, 116))
                        let expectedFloor = min(max(hasFootnotes ? 240 : 116, chip), ceiling)
                        #expect(width >= expectedFloor)
                        #expect(width <= ceiling)
                    }
                }
            }
        }

        // Speed stays compact.
        let speedMenu = PlayerMenu.speed(PlayerViewModel.playbackRates, selected: 1)
        let speedWidth = TrackMenuPanelWidth.width(for: speedMenu, chipWidth: 42, availableWidth: 1000, isPad: true)
        #expect(speedWidth >= MenuSize.minWidth && speedWidth <= MenuSize.minWidth + 24, "\(speedWidth) pt")
    }

    /// A row whose title is its widest line, and one whose detail is, with a badge.
    private static let menus: [PlayerMenu] = [
        .audio([AudioTrack(id: .jellyfinStream(1), displayName: "Director's Commentary", languageCode: "eng",
                           detailLabel: "Dolby Digital · 5.1", isTranscode: false, transcodeTarget: nil)],
               selected: nil),
        .subtitles([SubtitleTrack(id: .jellyfinStream(2), displayName: "Spanish", languageCode: "spa",
                                  isForced: true, detailLabel: "ASS · Embedded")],
                   selected: nil, loading: nil),
    ]

    /// The panel sets its width from UIKit fonts before SwiftUI draws a row.
    @Test("a track menu is as wide as its widest row draws", arguments: menus)
    func menuHoldsItsWidestRow(menu: PlayerMenu) {
        let width = TrackMenuPanelWidth.width(for: menu, chipWidth: 42, availableWidth: 1000, isPad: true)
        let rows = VStack { TrackMenuRows(menu: menu, onPick: { _ in }) }.fixedSize().padding(.horizontal, Space.s8)
        let drawn = UIHostingController(rootView: rows).sizeThatFits(in: CGSize(width: 1000, height: 1000)).width
        #expect(width >= drawn && width <= drawn + Space.s12, "\(width) for \(drawn)")
    }
}
