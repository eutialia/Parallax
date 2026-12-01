/// The seeks an engine has issued and not seen return: the seek-settle contract's whole state on
/// `AVKitEngine` (see `PlaybackState`).
///
/// While a window is open, `player.currentTime()` is the clock the seek is moving away from.
/// AVPlayer reports that transitional clock through the periodic observer and the
/// `timeControlStatus` KVO with no marker of its own, so every beat those publish is `.stale`.
/// Overlapping seeks each own a window, and only the newest landing can produce an `.observed`
/// beat.
///
/// Two events close every window at once and start a new batch: the item they were issued
/// against goes (a reload), and the newest seek lands, which means AVFoundation has moved past
/// every older one, a load's resume still queued against a not-yet-ready item included. A
/// seek's return can outlive its batch: AVFoundation promises nothing about resuming a
/// `player.seek` whose item was replaced. Its window was already closed with the batch, so its
/// late return changes nothing. Closing without the batch would be worse than not closing: that
/// return would take the count below zero, and the clock would read `.stale` for the rest of
/// the session.
struct SeekWindows: Equatable, Sendable {
    /// One seek, as it was issued.
    struct Seek: Equatable, Sendable {
        fileprivate let batch: Int
        /// Issue order. Nil for a load's resume seek, which never lands as the newest.
        fileprivate let serial: Int?
    }

    private var open = 0
    private var batch = 0
    private var latestSerial = 0

    /// Where the position of a beat read off the player's clock comes from: `.observed` with no
    /// seek outstanding, `.stale` with one. Never `.projected`: the engine extrapolates nothing,
    /// and the clock reads the pre-seek value until AVPlayer moves it. `.observed` is the weak
    /// form, "AVPlayer returned from the latest seek", not "the clock reached the target".
    var provenance: PositionProvenance { open == 0 ? .observed : .stale }

    /// Opens a window for the seek a load queues to its start time.
    mutating func openingResume() -> Seek {
        open += 1
        return Seek(batch: batch, serial: nil)
    }

    /// Opens a window for a `seek(to:)`, the newest of all.
    mutating func opening() -> Seek {
        open += 1
        latestSerial += 1
        return Seek(batch: batch, serial: latestSerial)
    }

    /// Whether no `seek(to:)` was issued after `seek`, whatever has closed since.
    func isNewest(_ seek: Seek) -> Bool {
        seek.serial == latestSerial
    }

    /// Closes `seek`'s window as AVPlayer returns from it. True when it landed: it finished, it is
    /// the newest, and its batch is still open. Every other window closes with it then.
    mutating func closing(_ seek: Seek, finished: Bool) -> Bool {
        guard seek.batch == batch else { return false }
        guard finished, isNewest(seek) else {
            open -= 1
            return false
        }
        closeAll()
        return true
    }

    /// Closes every window: the item they were issued against is gone.
    mutating func closeAll() {
        batch &+= 1
        open = 0
    }
}
