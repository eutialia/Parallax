import CoreMedia
import Foundation
import Observation
import ParallaxFeatures
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Synchronization

/// What the lock screen would show, and the remote commands a headset or the lock screen sends,
/// without touching `MPNowPlayingInfoCenter`, a process-wide service whose contents leak between
/// cases.
@Observable
@MainActor
final class SpyNowPlaying: NowPlayingUpdating {
    struct Update: Equatable {
        let position: Double
        let duration: Double
        let rate: Double
        let defaultRate: Double
        let title: String
    }

    private(set) var configureCount = 0
    private(set) var updates: [(position: CMTime, duration: CMTime, rate: Double, defaultRate: Double, title: String)] = []
    private(set) var clearCount = 0
    private(set) var onToggle: (@MainActor () -> Void)?
    private(set) var onPlay: (@MainActor () -> Void)?
    private(set) var onPause: (@MainActor () -> Void)?
    private(set) var onSeek: (@MainActor (CMTime) -> Void)?

    /// The last thing the lock screen shows, nil before anything is shown or once it is cleared.
    var shown: Update? {
        guard let last = updates.last, updates.count > clearedAt else { return nil }
        return Update(
            position: last.position.seconds, duration: last.duration.seconds, rate: last.rate, defaultRate: last.defaultRate,
            title: last.title)
    }

    private var clearedAt = 0

    func configure(
        onSeek: @escaping @MainActor (CMTime) -> Void,
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void,
        onToggle: @escaping @MainActor () -> Void
    ) {
        configureCount += 1
        self.onSeek = onSeek
        self.onPlay = onPlay
        self.onPause = onPause
        self.onToggle = onToggle
    }

    func update(position: CMTime, duration: CMTime, rate: Double, defaultRate: Double, title: String) {
        updates.append((position, duration, rate, defaultRate, title))
    }

    func clear() {
        clearCount += 1
        clearedAt = updates.count
    }
}

/// Every Now Playing the app built, one per player, in build order.
@MainActor
final class NowPlayingLedger {
    private(set) var built: [SpyNowPlaying] = []

    func make() -> SpyNowPlaying {
        let spy = SpyNowPlaying()
        built.append(spy)
        return spy
    }
}

/// One distinct `FakePlaybackEngine` per factory call, kept in build order, so an engine rebuild
/// is a second entry rather than one object replaying two sessions' calls.
@Observable
@MainActor
final class EngineLedger {
    private(set) var engines: [FakePlaybackEngine] = []
    var count: Int { engines.count }
    var first: FakePlaybackEngine? { engines.first }

    /// The newest engine. Read only after a start that built one.
    var live: FakePlaybackEngine { engines.last! }

    /// Set, every engine built from then on parks its `load`, as `AVKitEngine` does while the
    /// display switches to the asset's mode, until that engine releases it.
    var holdsLoads = false

    func make() -> FakePlaybackEngine {
        let engine = FakePlaybackEngine()
        if holdsLoads { engine.hold(.load) }
        engines.append(engine)
        return engine
    }
}

/// Parks a call until the scenario lets it through. Armed explicitly, so the calls before the
/// window the scenario stands in pass.
final class ResolveGate: Sendable {
    private struct State {
        var armed = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    func arm() { state.withLock { $0.armed = true } }

    var hasParked: Bool { state.withLock { !$0.waiters.isEmpty } }

    /// How many calls are parked here now.
    var parkedCount: Int { state.withLock { $0.waiters.count } }

    func wait() async {
        guard state.withLock({ $0.armed }) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // Re-read under the lock: an `open()` between the check above and here would strand
            // this continuation.
            let resumeNow = state.withLock { s -> Bool in
                guard s.armed else { return true }
                s.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    /// Disarms and releases everything parked.
    func open() {
        let parked = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.armed = false
            defer { s.waiters = [] }
            return s.waiters
        }
        parked.forEach { $0.resume() }
    }
}
