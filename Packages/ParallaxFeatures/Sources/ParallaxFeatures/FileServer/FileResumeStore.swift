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

    /// Storage shape: one dictionary under `file.resume.v2`, entry per server and item —
    /// `["pos": seconds, "at": epochSeconds]`. `at` orders LRU eviction.
    private static let key = "file.resume.v2"
    /// Where SMB positions were kept by item alone, before they carried their server. The first
    /// SMB server to ask for one takes it.
    private static let itemOnlyKey = "smb.resume.v1"
    /// The resume policy's three numbers. Internal rather than private so the tests assert against
    /// the values the store actually applies instead of re-typing them — a retune then shows up as a
    /// deliberate edit here, not as a silently-still-green test.
    static let maxEntries = 500
    static let minimumProgressSeconds: Double = 5
    static let completionFraction: Double = 0.95

    public init(defaults: UserDefaults) {
        self.defaults = defaults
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

    /// Applies the resume rules: below the 5s floor → clear; at ≥95% of a known
    /// duration → clear (finished); otherwise write, evicting the oldest entries
    /// past the LRU cap.
    public func save(position: CMTime, duration: CMTime?, for key: FileResumeKey) {
        let seconds = CMTimeGetSeconds(position)
        guard seconds.isFinite, seconds >= Self.minimumProgressSeconds else {
            clear(key)
            return
        }
        if let duration, duration.isNumeric {
            let total = CMTimeGetSeconds(duration)
            if total > 0, seconds / total >= Self.completionFraction {
                clear(key)
                return
            }
        }
        var all = entries()
        all[key.stored] = ["pos": seconds, "at": Date.now.timeIntervalSince1970]
        if all.count > Self.maxEntries {
            let overflow = all.count - Self.maxEntries
            for (key, _) in all.sorted(by: { ($0.value["at"] ?? 0) < ($1.value["at"] ?? 0) }).prefix(overflow) {
                all.removeValue(forKey: key)
            }
        }
        defaults.set(all, forKey: Self.key)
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
