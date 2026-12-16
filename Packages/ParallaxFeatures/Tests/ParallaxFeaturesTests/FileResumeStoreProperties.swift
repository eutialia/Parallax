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

    private static let previous: [FileProgress?] = [nil, .finished, .partway(position: 600, length: 7200)]

    @Test("Short of the floor, or not a number, a position is never kept, and a finished film stays finished",
          arguments: positions.filter { !pastTheFloor($0.position) }, previous)
    func belowTheFloorIsDropped(stop: (position: Double, duration: Double?), was: FileProgress?) {
        let finished = stop.duration.map { $0 > 0 && stop.position.isFinite && stop.position / $0 >= Self.fraction } ?? false
        let after = FileResumeStore.progress(after: stop.position, of: stop.duration, was: was)
        #expect(after == (finished || was == .finished ? .finished : nil))
    }

    @Test("Past the floor, a position is kept with the length when it is known, until it reaches the completion point of that length",
          arguments: positions.filter { pastTheFloor($0.position) }, previous)
    func pastTheFloorIsKeptUntilTheEnd(stop: (position: Double, duration: Double?), was: FileProgress?) {
        let known = stop.duration.flatMap { $0 > 0 ? $0 : nil }
        let finished = known.map { stop.position / $0 >= Self.fraction } ?? false
        let after = FileResumeStore.progress(after: stop.position, of: stop.duration, was: was)
        #expect(after == (finished ? .finished : .partway(position: stop.position, length: known)))
    }

    private static let stores: [[String: [String: Double]]] = {
        var random = SeededGenerator(seed: 0xF11E_0500)
        return (0..<60).map { _ in
            let count = Int.random(in: 0...12, using: &random)
            return Dictionary(uniqueKeysWithValues: (0..<count).map { n in
                // Repeated stamps, as saves inside one second write.
                let at = Double(Int.random(in: 0...5, using: &random))
                return ("item-\(n)", Bool.random(using: &random) ? ["pos": 60, "at": at] : ["done": 1, "at": at])
            })
        }
    }()

    @Test("Past either cap, the newest of each stay and only older ones go, so finishing a film never pushes out a position",
          arguments: stores, [(0, 3), (1, 1), (4, 2), (12, 12)])
    func theNewestOfEachStay(_ entries: [String: [String: Double]], caps: (partway: Int, finished: Int)) {
        let kept = FileResumeStore.kept(entries, partway: caps.partway, finished: caps.finished)
        #expect(kept.allSatisfy { entries[$0.key] == $0.value })
        for (isDone, cap) in [(false, caps.partway), (true, caps.finished)] {
            let all = entries.filter { ($0.value["done"] != nil) == isDone }
            let stayed = all.filter { kept[$0.key] != nil }
            #expect(stayed.count == min(cap, all.count))
            let oldestKept = stayed.values.compactMap { $0["at"] }.min() ?? .infinity
            let newestDropped = all.filter { kept[$0.key] == nil }.values.compactMap { $0["at"] }.max() ?? -.infinity
            #expect(newestDropped <= oldestKept)
        }
    }
}
