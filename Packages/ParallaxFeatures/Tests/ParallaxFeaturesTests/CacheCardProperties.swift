import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import Testing

/// What the Storage card shows as size reads and clears start and land in any order.
@Suite("The storage card")
struct CacheCardProperties {
    enum Step: CustomStringConvertible {
        /// A size read starts.
        case startRead
        /// The read at this place among the ones still out lands with this size.
        case landRead(Int, Int64)
        /// Clear is pressed.
        case clear
        /// The running wipe finishes.
        case landClear

        var description: String {
            switch self {
            case .startRead: "read"
            case .landRead(let place, let bytes): "landRead(\(place), \(bytes))"
            case .clear: "clear"
            case .landClear: "landClear"
            }
        }
    }

    /// Random interleavings of reads and clears. Reads land in any order; Clear is pressed again
    /// while a wipe runs.
    private static let runs: [[Step]] = {
        var random = SeededGenerator(seed: 0xCAC4E)
        return (0..<300).map { _ in
            var steps: [Step] = []
            var readsOut = 0
            var wiping = false
            for _ in 0..<Int.random(in: 1...16, using: &random) {
                var choices: [Step] = [.startRead, .clear]
                if readsOut > 0 {
                    choices.append(.landRead(Int.random(in: 0..<readsOut, using: &random), Int64.random(in: 1...9, using: &random) * 1000))
                }
                if wiping { choices.append(.landClear) }
                let step = choices.randomElement(using: &random)!
                switch step {
                case .startRead: readsOut += 1
                case .landRead: readsOut -= 1
                case .clear: wiping = true
                case .landClear: wiping = false
                }
                steps.append(step)
            }
            return steps
        }
    }()

    @Test("The card shows Clearing while a wipe runs, Empty after it until a read begun since lands, and a Clear pressed during a wipe wipes nothing",
          arguments: runs)
    func readsAndClears(_ steps: [Step]) {
        var card = CacheCard()
        var wipes = 0
        var wiping = false
        // Each read still out: its ticket, and whether a wipe started or finished since it began.
        var reads: [(ticket: Int, overtaken: Bool)] = []
        var expected = CacheCard.Shown.calculating
        var expectedWipes = 0

        for step in steps {
            switch step {
            case .startRead:
                reads.append((card.ticket, wiping))
            case .landRead(let place, let bytes):
                let read = reads.remove(at: place)
                card.measured(bytes, ticket: read.ticket)
                if !read.overtaken { expected = .size(bytes) }
            case .clear:
                if card.beginClear() { wipes += 1 }
                if !wiping {
                    expectedWipes += 1
                    wiping = true
                    reads = reads.map { ($0.ticket, true) }
                    expected = .clearing
                }
            case .landClear:
                card.endClear()
                wiping = false
                reads = reads.map { ($0.ticket, true) }
                expected = .size(0)
            }
            #expect(card.shown == expected, "after \(step)")
        }
        #expect(wipes == expectedWipes)
    }
}
