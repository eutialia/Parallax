import ParallaxCoreTestSupport
import Testing
@testable import ParallaxPlayback

/// `SeekWindows` over generated runs of seeks, resumes, reloads and returns, held to a naive
/// model: the set of seeks of the current batch that have not returned.
@Suite("SeekWindows — properties")
struct SeekWindowsProperties {
    private enum Event {
        case resume
        case seek
        case reload
        /// Returns the issued seek at this place among those not yet returned, if there is one.
        case returns(pick: Int, finished: Bool)
    }

    /// Mostly seeks and returns, so windows overlap; reloads rarely, so batches run long enough
    /// to hold several.
    private static func events(using random: inout SeededGenerator) -> [Event] {
        (0..<Int.random(in: 0...40, using: &random)).map { _ in
            switch Int.random(in: 0..<10, using: &random) {
            case 0: .resume
            case 1: .reload
            case 2...4: .seek
            default: .returns(pick: Int.random(in: 0..<8, using: &random), finished: Bool.random(using: &random))
            }
        }
    }

    @Test("the clock is observed exactly when no seek of the current batch is out, and only the newest seek's finished return lands")
    func windowsFollowTheSeeksOut() {
        let seed = UInt64(0x7365_656B_73)
        var random = SeededGenerator(seed: seed)
        for _ in 0..<2_000 {
            let events = Self.events(using: &random)
            var windows = SeekWindows()
            // Model: every seek issued and not returned, by issue number, and which of them
            // still have their window open.
            var issued: [(id: Int, seek: SeekWindows.Seek, isResume: Bool)] = []
            var open: Set<Int> = []
            var newest: Int?
            for (step, event) in events.enumerated() {
                let context = "seed \(seed), step \(step) of \(events)"
                switch event {
                case .resume:
                    issued.append((step, windows.openingResume(), true))
                    open.insert(step)
                case .seek:
                    issued.append((step, windows.opening(), false))
                    open.insert(step)
                    newest = step
                case .reload:
                    windows.closeAll()
                    open = []
                case .returns(let pick, let finished):
                    guard !issued.isEmpty else { continue }
                    let returning = issued.remove(at: pick % issued.count)
                    let isNewest = !returning.isResume && returning.id == newest
                    #expect(windows.isNewest(returning.seek) == isNewest, "\(context)")
                    let lands = open.contains(returning.id) && finished && isNewest
                    #expect(windows.closing(returning.seek, finished: finished) == lands, "\(context)")
                    if lands { open = [] } else { open.remove(returning.id) }
                }
                #expect(windows.provenance == (open.isEmpty ? .observed : .stale), "\(context)")
            }
        }
    }
}
