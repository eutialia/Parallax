import Foundation
import ParallaxCore

/// A chapter as a file stores it.
struct StoredChapter: Sendable, Equatable {
    /// Nanoseconds in the file's own time.
    let start: Int64
    let name: String?
}

extension [StoredChapter] {
    /// The chapters as the player lists them, timed from `zero`, the time in the file that the
    /// player's clock starts at. In time order and numbered from zero. Of the chapters that
    /// start at or before `zero`, the last one is playing there and starts at zero, and the
    /// rest are gone. Of chapters that start together, the first stored stays.
    func chapters(from zero: Int64) -> [Chapter] {
        let apart = enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .reduce(into: [StoredChapter]()) { kept, chapter in
                if kept.last?.start != chapter.element.start { kept.append(chapter.element) }
            }
        let playing = apart.dropFirst(apart.lastIndex { $0.start <= zero } ?? 0)
        return playing.enumerated().map { index, chapter in
            Chapter(
                index: index, name: chapter.name.flatMap { $0.isEmpty ? nil : $0 },
                start: Swift.max(.zero, .nanoseconds(chapter.start) - .nanoseconds(zero)))
        }
    }
}
