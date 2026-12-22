import Foundation
import ParallaxFeatures
import SwiftUI
import Testing
@testable import Parallax

/// The scrub bar's provisional marks: the comet sweeping a committed jump, the concrete
/// indicator crossing from A to B when the seek lands, and the band tinting the span between.
@Suite("Scrub indicators")
@MainActor
struct ScrubIndicatorProperties {
    /// Track fractions at both ends, a hair inside them, and the usual middle.
    private static let fractions = [0, 0.001, 0.28, 0.5, 0.72, 0.999, 1]

    /// Every jump between two of those fractions, both ways, and no jump at all.
    private static let deltas = fractions.flatMap { from in fractions.map { SeekDelta(from: from, to: $0) } }

    /// Travel progress past both ends, as a pinned preview can ask for, and fine steps inside.
    private static let progresses = [-4, -0.01, 0, 1, 1.01, 9] + stride(from: 0.0, through: 1.0, by: 0.01).map { $0 }

    // MARK: The comet's sweep

    @Test("the sweep phase runs from 0 toward 1 once per sweep, from any anchor, before it as well as after")
    func phaseRampsOncePerSweep() {
        let sweep = ScrubTravel.sweepSeconds
        let anchors = [Date(timeIntervalSinceReferenceDate: 0), Date(timeIntervalSinceReferenceDate: 817_000_000)]
        let offsets = [-sweep * 3.5, -sweep, -0.3, -0.001, 0, 0.001, sweep / 4, sweep * 0.999, sweep, sweep * 2.5, 3600]
            + stride(from: -2.0, through: 2.0, by: 0.013).map { $0 }
        for anchor in anchors {
            for offset in offsets {
                let phase = ScrubDeltaPulse.phase(at: anchor.addingTimeInterval(offset), since: anchor)
                #expect(phase >= 0 && phase < 1, "\(offset) s from the anchor")
                let expected = offset / sweep - (offset / sweep).rounded(.down)
                let gap = abs(phase - expected)
                #expect(min(gap, 1 - gap) < 1e-5, "\(offset) s from the anchor: \(phase), not \(expected)")
            }
        }
    }

    /// It plays under the scrub bubble, so it is felt rather than seen: brightest as the comet
    /// crosses the middle, faint at the phase edges where the comet is off the segment, and with
    /// no step at the wrap.
    @Test("the settle breath swells once per sweep, symmetric about the middle, and stays faint")
    func breathSwellsOncePerSweep() {
        let phases = stride(from: 0.0, through: 1.0, by: 0.01).map { $0 }
        let breaths = phases.map(ScrubTravel.breath(atPhase:))
        #expect(breaths.allSatisfy { $0 > 0 && $0 <= 0.12 })
        #expect(abs(ScrubTravel.breath(atPhase: 0) - ScrubTravel.breath(atPhase: 1)) < 1e-12)
        for phase in phases {
            #expect(abs(ScrubTravel.breath(atPhase: phase) - ScrubTravel.breath(atPhase: 1 - phase)) < 1e-12)
        }
        let rising = phases.filter { $0 <= 0.5 }.map(ScrubTravel.breath(atPhase:))
        #expect(zip(rising, rising.dropFirst()).allSatisfy { $0 < $1 })
    }

    // MARK: The crossing

    @Test("the concrete indicator starts the crossing on A, ends it on B, moves only between them, and clamps outside")
    func crossingRunsFromAToB() {
        let width: CGFloat = 1_000
        for delta in Self.deltas {
            let a = CGFloat(delta.from) * width, b = CGFloat(delta.to) * width
            var previous = a
            for progress in Self.progresses.sorted() {
                let drawn = b + ScrubTravel.offset(delta, width: width, progress: progress)
                #expect(drawn >= min(a, b) - 1e-9 && drawn <= max(a, b) + 1e-9, "\(delta) at \(progress)")
                #expect(abs(drawn - a) >= abs(previous - a) - 1e-9, "\(delta) at \(progress) turned back")
                previous = drawn
                if progress <= 0 { #expect(abs(drawn - a) < 1e-9, "\(delta) at \(progress)") }
                if progress >= 1 { #expect(drawn == b, "\(delta) at \(progress)") }
            }
            #expect(abs(b + ScrubTravel.parkOffset(delta, width: width) - a) < 1e-9, "\(delta) parked")
        }
    }

    /// The ghost is the destination marker: legible for the first half of the crossing, gone at
    /// touchdown, and never brightening again on the way.
    @Test("the ghost holds through the first half of the crossing, only fades, and is gone on arrival")
    func ghostDissolvesOnArrival() {
        let opacities = Self.progresses.sorted().map { ($0, ScrubTravel.ghostOpacity(atTravel: $0)) }
        for (progress, opacity) in opacities {
            #expect(opacity >= 0 && opacity <= 1, "\(progress)")
            if progress <= 0.5 { #expect(opacity == 1, "\(progress)") }
            if progress >= 1 { #expect(opacity == 0, "\(progress)") }
        }
        #expect(zip(opacities, opacities.dropFirst()).allSatisfy { $0.1 >= $1.1 })
    }

    /// The flare is the landing, so it is dark for the approach and full at touchdown, and it
    /// only swells: a dip mid-rise would read as two landings.
    @Test("the arrival flare stays dark until late in the crossing, only swells, and is full on arrival")
    func bloomLightsOnArrival() {
        let blooms = Self.progresses.sorted().map { ($0, ScrubTravel.bloom(atTravel: $0)) }
        for (progress, bloom) in blooms {
            #expect(bloom >= 0 && bloom <= 1, "\(progress)")
            if progress <= ScrubTravel.bloomOnset { #expect(bloom == 0, "\(progress)") }
            if progress >= 1 { #expect(bloom == 1, "\(progress)") }
        }
        #expect(zip(blooms, blooms.dropFirst()).allSatisfy { $0.1 <= $1.1 })
    }

    /// The comet is the crossing's trail, so the dot arrives while it is still sweeping; the
    /// flare that lights on touchdown is out before the next crossing could light another; and
    /// the bar stays up until the crossing, the flare and the comet's fade have all played.
    @Test("the landing's timings nest: crossing inside one sweep, the flare's decay inside one crossing, the bar outlasting both")
    func landingTimingsNest() {
        #expect(ScrubTravel.seconds > 0 && ScrubTravel.seconds < ScrubTravel.sweepSeconds)
        #expect(ScrubTravel.bloomOnset > 0 && ScrubTravel.bloomOnset < 1)
        #expect(ScrubTravel.bloomFadeSeconds > 0 && ScrubTravel.bloomFadeSeconds <= ScrubTravel.seconds)
        #expect(ScrubTravel.landingSeconds >= ScrubTravel.seconds + ScrubTravel.bloomFadeSeconds)
        #expect(ScrubTravel.landingSeconds >= ScrubTravel.seconds + ScrubTravel.fadeSeconds)
    }

    /// The model drops the flight on the beat the seek lands, which is the beat the crossing
    /// earns, so the bar parks the indicator on its own retained copy until the crossing launches.
    @Test("the indicator parks on the live flight, else the retained one, until that span's crossing has launched")
    func parkedUntilTheCrossingLaunches() {
        let spans: [SeekSpan?] = [nil] + (7...8).map { SeekSpan(id: UInt64($0), delta: SeekDelta(from: 0.28, to: 0.72)) }
        let launches: [UInt64?] = [nil, 7, 8, 9]
        for flight in spans {
            for retained in spans {
                for launched in launches {
                    let parked = ScrubTravel.parked(flight: flight, retained: retained, launched: launched)
                    let candidate = flight ?? retained
                    #expect(parked == (candidate?.id == launched ? nil : candidate),
                            "flight \(String(describing: flight?.id)), retained \(String(describing: retained?.id)), launched \(String(describing: launched))")
                }
            }
        }
    }

    // MARK: The band

    @Test("the band is ink over the played fill and lift past it, split exactly where the fill's edge crosses it")
    func bandSplitsAtTheFillEdge() {
        let edges = [-0.5] + stride(from: 0.0, through: 1.0, by: 0.005).map { $0 } + [1.5]
        for span in Self.deltas {
            let lower = min(span.from, span.to), upper = max(span.from, span.to)
            var previous = 0.0
            for edge in edges {
                let split = ScrubSpanBand<EmptyView>.splitLocation(span: span, fillEdge: edge)
                #expect(split >= 0 && split <= 1 && split >= previous, "\(span) at \(edge)")
                previous = split
                if edge >= upper { #expect(split == 1, "\(span) at \(edge)") }
                if edge < lower || (edge == lower && lower < upper) { #expect(split == 0, "\(span) at \(edge)") }
                if edge > lower && edge < upper {
                    #expect(abs(lower + split * (upper - lower) - edge) < 1e-9, "\(span) at \(edge)")
                }

                let stops = ScrubSpanBand<EmptyView>.stops(span: span, fillEdge: edge, intensity: 1)
                #expect(stops.map(\.location) == [0, CGFloat(split), CGFloat(split), 1], "\(span) at \(edge)")
                #expect(stops[0].color == stops[1].color && stops[2].color == stops[3].color, "\(span) at \(edge)")
                let tinted = ScrubSpanBand<EmptyView>.stops(span: span, fillEdge: edge, intensity: 1, accent: .red)
                #expect(tinted[0].color == stops[0].color, "the ink over the fill ignores the artwork at \(edge)")
                #expect(tinted[2].color != stops[2].color, "the lift past the fill takes the artwork's accent at \(edge)")
            }
        }
    }

    @Test("the band fades with its pulse, from nothing, on both sides of the fill's edge")
    func bandFadesWithItsPulse() {
        let strengths = stride(from: 0.0, through: 1.0, by: 0.1).map { intensity in
            ScrubSpanBand<EmptyView>.stops(span: SeekDelta(from: 0.2, to: 0.8), fillEdge: 0.5, intensity: intensity)
                .map { $0.color.resolve(in: EnvironmentValues()).opacity }
        }
        #expect(strengths[0].allSatisfy { $0 == 0 })
        for (fainter, stronger) in zip(strengths, strengths.dropFirst()) {
            #expect(zip(fainter, stronger).allSatisfy { $0 < $1 }, "\(fainter) then \(stronger)")
        }
    }
}
