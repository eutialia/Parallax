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

/// Local resume positions for file-server playback, which no server holds, keyed by server and
/// item.
/// UserDefaults-backed: positions are tiny, and the 500-entry LRU cap bounds growth.
/// Mirrors `ResumePolicy`'s rules: nothing below 5s (a misclick isn't progress),
/// cleared at ≥95% of a KNOWN duration (a finished film restarts from the top).
/// A nil/indefinite duration skips the 95% rule — an incomplete file's estimated
/// runtime must never wipe real progress.
///
/// An `actor` (not `@MainActor`): UserDefaults is thread-safe, the resolver calls in
/// from off-main, and the VM's beat handler fire-and-forgets writes into it.
public actor FileResumeStore {
    private let defaults: UserDefaults
    /// Stamps each save, which orders eviction.
    private let now: @Sendable () -> Date

    /// Storage shape: one dictionary under `file.resume.v2`, entry per server and item —
    /// `["pos": seconds, "at": epochSeconds]`. `at` orders LRU eviction.
    private static let key = "file.resume.v2"
    /// Where SMB positions were kept by item alone, before they carried their server. The first
    /// SMB server to ask for one takes it.
    private static let itemOnlyKey = "smb.resume.v1"
    static let maxEntries = 500
    static let minimumProgressSeconds: Double = 5
    static let completionFraction: Double = 0.95

    public init(defaults: UserDefaults, now: @escaping @Sendable () -> Date) {
        self.defaults = defaults
        self.now = now
    }

    /// The saved resume offset, or nil when the item has none (never saved,
    /// cleared as finished, or evicted).
    public func resumeTime(for key: FileResumeKey) -> CMTime? {
        guard let seconds = (entries()[key.stored] ?? adoptItemOnlyEntry(for: key))?["pos"], seconds > 0 else { return nil }
        return CMTime(seconds: seconds, preferredTimescale: 600)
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

    /// Writes the position when `keeps` it, evicting the oldest entries past the cap, and clears the
    /// entry otherwise.
    public func save(position: CMTime, duration: CMTime?, for key: FileResumeKey) {
        let seconds = CMTimeGetSeconds(position)
        let total = duration.flatMap { $0.isNumeric ? CMTimeGetSeconds($0) : nil }
        guard Self.keeps(position: seconds, of: total) else {
            clear(key)
            return
        }
        var all = entries()
        all[key.stored] = ["pos": seconds, "at": now().timeIntervalSince1970]
        defaults.set(Self.newest(Self.maxEntries, of: all), forKey: Self.key)
    }

    /// Whether a position `seconds` into a file `duration` seconds long is worth resuming: at or past
    /// the floor, and short of the completion fraction when the duration is known. An unknown
    /// duration never clears, so an incomplete file's estimated runtime cannot wipe real progress.
    nonisolated static func keeps(position seconds: Double, of duration: Double?) -> Bool {
        guard seconds.isFinite, seconds >= minimumProgressSeconds else { return false }
        guard let duration, duration > 0 else { return true }
        return seconds / duration < completionFraction
    }

    /// The `cap` most recently stamped of `entries`.
    nonisolated static func newest(_ cap: Int, of entries: [String: [String: Double]]) -> [String: [String: Double]] {
        guard entries.count > cap else { return entries }
        return Dictionary(
            uniqueKeysWithValues: entries.sorted { ($0.value["at"] ?? 0) > ($1.value["at"] ?? 0) }.prefix(cap).map { ($0.key, $0.value) })
    }

    public func clear(_ key: FileResumeKey) {
        var all = entries()
        guard all.removeValue(forKey: key.stored) != nil else { return }
        defaults.set(all, forKey: Self.key)
    }

    private func entries() -> [String: [String: Double]] {
        defaults.dictionary(forKey: Self.key) as? [String: [String: Double]] ?? [:]
    }
}
