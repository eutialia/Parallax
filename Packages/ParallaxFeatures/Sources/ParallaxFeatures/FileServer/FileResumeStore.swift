import Foundation
import CoreMedia
import ParallaxCore
import ParallaxJellyfin

/// Where a resume position is filed: one item on one server. Two servers can hold the same share
/// and path, and each keeps its own position.
public nonisolated struct FileResumeKey: Hashable, Sendable {
    public let server: ServerID
    public let item: ItemID

    public init(server: ServerID, item: ItemID) {
        self.server = server
        self.item = item
    }

    fileprivate var stored: String { "\(server.rawValue)\n\(item.rawValue)" }
}

/// How far a file-server film has been watched.
public nonisolated enum FileProgress: Equatable, Sendable {
    /// Stopped `position` seconds into a film `length` seconds long, or of unknown length.
    case partway(position: Double, length: Double?)
    /// Played to its end, or closed past `FileResumeStore.completionFraction` of a known length.
    case finished

    /// Where playback resumes: the position while partway, nothing once finished.
    public var resumePosition: Double? {
        guard case .partway(let position, _) = self else { return nil }
        return position
    }
}

/// Local watch progress for file-server playback, which no server holds, keyed by server and
/// item.
/// UserDefaults-backed: entries are tiny, and two LRU caps bound growth, one for films partway
/// and a larger one for films finished, so finishing a film never pushes out a position.
/// Mirrors `ResumePolicy`'s rules: nothing below 5s is progress (a misclick isn't), and a film
/// closed at ≥95% of a KNOWN length is finished, so it restarts from the top. A nil/indefinite
/// length never finishes a film, so an incomplete file's estimated runtime can't end real progress.
///
/// An `actor` (not `@MainActor`): UserDefaults is thread-safe, the resolver calls in
/// from off-main, and the VM's beat handler fire-and-forgets writes into it.
public actor FileResumeStore {
    private let defaults: UserDefaults
    /// Stamps each save, which orders eviction.
    private let now: @Sendable () -> Date

    /// Storage shape: one dictionary under `file.resume.v2`, entry per server and item —
    /// `["pos": seconds, "len": seconds, "at": epochSeconds]` partway (`len` only when known),
    /// `["done": 1, "at": epochSeconds]` finished. `at` orders LRU eviction.
    private static let key = "file.resume.v2"
    /// Where SMB positions were kept by item alone, before they carried their server. The first
    /// SMB server to ask for one takes it.
    private static let itemOnlyKey = "smb.resume.v1"
    static let maxPartway = 500
    static let maxFinished = 2000
    static let minimumProgressSeconds: Double = 5
    static let completionFraction: Double = 0.95

    public init(defaults: UserDefaults, now: @escaping @Sendable () -> Date) {
        self.defaults = defaults
        self.now = now
    }

    /// The saved resume offset, or nil when the item has none (never saved, finished, or
    /// evicted).
    public func resumeTime(for key: FileResumeKey) -> CMTime? {
        guard let seconds = progress(for: key)?.resumePosition, seconds > 0 else { return nil }
        return CMTime(seconds: seconds, preferredTimescale: 600)
    }

    /// How far the item has been watched, or nil when it never was (or was evicted).
    public func progress(for key: FileResumeKey) -> FileProgress? {
        (entries()[key.stored] ?? adoptItemOnlyEntry(for: key)).flatMap(Self.progress(of:))
    }

    /// Moves an SMB item's position from where it was kept by item alone to `key`.
    private func adoptItemOnlyEntry(for key: FileResumeKey) -> [String: Double]? {
        guard key.server.rawValue.hasPrefix("smb-"),
              var itemOnly = defaults.dictionary(forKey: Self.itemOnlyKey) as? [String: [String: Double]],
              let entry = itemOnly.removeValue(forKey: key.item.rawValue) else { return nil }
        var all = entries()
        all[key.stored] = entry
        defaults.set(all, forKey: Self.key)
        if itemOnly.isEmpty {
            defaults.removeObject(forKey: Self.itemOnlyKey)
        } else {
            defaults.set(itemOnly, forKey: Self.itemOnlyKey)
        }
        return entry
    }

    /// Records the film stopped at `position` and returns what it now holds for `key`: partway,
    /// finished, or nothing.
    @discardableResult
    public func save(position: CMTime, duration: CMTime?, for key: FileResumeKey) -> FileProgress? {
        let seconds = CMTimeGetSeconds(position)
        let length = duration.flatMap { $0.isNumeric ? CMTimeGetSeconds($0) : nil }
        let saved = Self.progress(after: seconds, of: length, was: progress(for: key))
        write(saved, for: key)
        return saved
    }

    /// Records the film as played to its end.
    public func finish(_ key: FileResumeKey) {
        write(.finished, for: key)
    }

    /// Forgets everything saved for the film.
    public func clear(_ key: FileResumeKey) {
        write(nil, for: key)
    }

    /// What a film holds after it stops `seconds` into a film `length` seconds long, when it held
    /// `previous` before: finished at the completion fraction of a known length, partway past the
    /// floor, and otherwise nothing, except that a glance at a finished film leaves it finished.
    nonisolated static func progress(after seconds: Double, of length: Double?, was previous: FileProgress?) -> FileProgress? {
        let known = length.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if seconds.isFinite, let known, seconds / known >= completionFraction { return .finished }
        if seconds.isFinite, seconds >= minimumProgressSeconds { return .partway(position: seconds, length: known) }
        return previous == .finished ? .finished : nil
    }

    private nonisolated static func progress(of entry: [String: Double]) -> FileProgress? {
        if entry["done"] != nil { return .finished }
        guard let position = entry["pos"], position > 0 else { return nil }
        return .partway(position: position, length: entry["len"])
    }

    private func write(_ progress: FileProgress?, for key: FileResumeKey) {
        var all = entries()
        let stamp = now().timeIntervalSince1970
        switch progress {
        case .partway(let position, let length):
            all[key.stored] = ["pos": position, "at": stamp].merging(length.map { ["len": $0] } ?? [:]) { $1 }
        case .finished:
            all[key.stored] = ["done": 1, "at": stamp]
        case nil:
            guard all.removeValue(forKey: key.stored) != nil else { return }
        }
        defaults.set(Self.kept(all, partway: Self.maxPartway, finished: Self.maxFinished), forKey: Self.key)
    }

    /// The `partway` newest of `entries` still partway, and the `finished` newest finished.
    nonisolated static func kept(
        _ entries: [String: [String: Double]], partway: Int, finished: Int
    ) -> [String: [String: Double]] {
        let done = entries.filter { $0.value["done"] != nil }
        return newest(partway, of: entries.filter { $0.value["done"] == nil })
            .merging(newest(finished, of: done)) { $1 }
    }

    /// The `cap` most recently stamped of `entries`.
    nonisolated static func newest(_ cap: Int, of entries: [String: [String: Double]]) -> [String: [String: Double]] {
        guard entries.count > cap else { return entries }
        return Dictionary(
            uniqueKeysWithValues: entries.sorted { ($0.value["at"] ?? 0) > ($1.value["at"] ?? 0) }.prefix(cap).map { ($0.key, $0.value) })
    }

    private func entries() -> [String: [String: Double]] {
        defaults.dictionary(forKey: Self.key) as? [String: [String: Double]] ?? [:]
    }
}
