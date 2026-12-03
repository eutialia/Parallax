import Foundation
import ParallaxCore
import ParallaxPlayback

/// Where playback goes instead of into a stretch of a file that holds no pictures, and where
/// the seek bar marks the stretches. Times are seconds from the start of playback.
nonisolated enum EmptyStretchLanding {
    /// A moment this close to a stretch's end is past it. The engine reports where a seek to
    /// that end landed in its own ticks, which can read a hair before the end, and a seek
    /// target is rounded to a 600th of a second. Counted as inside, either would be sent to
    /// the same end again without end. No wider than that needs: a stretch ends half a
    /// picture into the one playback resumes in, and the picture before that one is no place
    /// to land.
    static let endTolerance = 0.005

    /// Where a seek to `target` lands when a stretch holds it. Nil when no stretch holds it.
    ///
    /// It lands at the stretch's end, or at `duration` where the stretch runs to the end of
    /// the file. Nil there too when nothing lies past the stretch.
    ///
    /// A seek back from `position` crosses the stretch instead, to as far before it as the
    /// target is before its end: a stretch counts for no time, and landing at its end would
    /// leave no step back able to cross it. It crosses one stretch only. Where that lands in
    /// or before an earlier one it lands at that one's end, so what plays between the two is
    /// not passed over.
    static func landing(
        seekingTo target: Double, from position: Double, in stretches: [EmptyStretch], duration: Double
    ) -> Double? {
        guard let stretch = holding(target, in: stretches) else { return nil }
        let start = seconds(stretch.start)
        let end = min(end(of: stretch), duration)
        guard end > target else { return nil }
        guard target < position, start > 0 else { return end }
        let earlierEnd = stretches.map { Self.end(of: $0) }.filter { $0 <= start }.max() ?? 0
        return max(start - (end - target), earlierEnd)
    }

    private static func holding(_ moment: Double, in stretches: [EmptyStretch]) -> EmptyStretch? {
        stretches.first { seconds($0.start) <= moment && moment < end(of: $0) - endTolerance }
    }

    /// The part of the bar each stretch covers, as fractions of `duration`. Empty with no
    /// known duration.
    static func fractions(of stretches: [EmptyStretch], duration: Double) -> [ClosedRange<Double>] {
        guard duration > 0 else { return [] }
        return stretches.compactMap { stretch in
            let start = (seconds(stretch.start) / duration).unitClamped
            let end = (min(end(of: stretch), duration) / duration).unitClamped
            return start < end ? start...end : nil
        }
    }

    private static func seconds(_ time: Duration) -> Double { time / .seconds(1) }

    private static func end(of stretch: EmptyStretch) -> Double { stretch.end.map(seconds) ?? .infinity }
}
