import Foundation
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import Testing

/// What a file-server resume position is kept for, and which positions survive the cap.
@Suite("A file-server resume position")
struct FileResumeStoreProperties {
    private static let floor = FileResumeStore.minimumProgressSeconds
    private static let fraction = FileResumeStore.completionFraction

    /// Durations a file reports: none, zero, negative, short, and a film.
    private static let durations: [Double?] = [nil, 0, -1, 30, 7200]

    /// Positions on and around the floor and the completion point of each duration, plus the
    /// values a broken clock or decode reports.
    private static let positions: [(position: Double, duration: Double?)] = durations.flatMap { duration in
        let edges = [floor - 0.001, floor, floor + 0.001, 0, -3, .nan, .infinity, 120]
            + (duration.map { [$0 * fraction - 0.001, $0 * fraction, $0 * fraction + 0.001, $0, $0 * 2] } ?? [])
        return edges.map { ($0, duration) }
    }

    private static func pastTheFloor(_ position: Double) -> Bool {
        position.isFinite && position >= floor
    }

    @Test("Short of the floor, or not a number, a position is never kept",
          arguments: positions.filter { !pastTheFloor($0.position) })
    func belowTheFloorIsDropped(position: Double, duration: Double?) {
        #expect(!FileResumeStore.keeps(position: position, of: duration))
    }

    @Test("Past the floor, a position is kept unless it reaches the completion point of a known duration",
          arguments: positions.filter { pastTheFloor($0.position) })
    func pastTheFloorIsKeptUntilTheEnd(position: Double, duration: Double?) {
        let finished = duration.map { $0 > 0 && position / $0 >= Self.fraction } ?? false
        #expect(FileResumeStore.keeps(position: position, of: duration) == !finished)
    }

    private static let stores: [[String: [String: Double]]] = {
        var random = SeededGenerator(seed: 0xF11E_0500)
        return (0..<60).map { _ in
            let count = Int.random(in: 0...12, using: &random)
            return Dictionary(uniqueKeysWithValues: (0..<count).map { n in
                // Repeated stamps, as saves inside one second write.
                ("item-\(n)", ["pos": 60, "at": Double(Int.random(in: 0...5, using: &random))])
            })
        }
    }()

    @Test("Past the cap, the newest positions stay and only older ones go", arguments: stores, [0, 1, 4, 12])
    func theNewestStay(_ entries: [String: [String: Double]], cap: Int) {
        let kept = FileResumeStore.newest(cap, of: entries)
        #expect(kept.count == min(cap, entries.count))
        #expect(kept.allSatisfy { entries[$0.key] == $0.value })
        let oldestKept = kept.values.compactMap { $0["at"] }.min() ?? .infinity
        let newestDropped = entries.filter { kept[$0.key] == nil }.values.compactMap { $0["at"] }.max() ?? -.infinity
        #expect(newestDropped <= oldestKept)
    }
}
