import Foundation
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import Testing

@Suite("FileThumbnailCache properties")
struct FileThumbnailCacheProperties {
    private static let base = FileThumbnailKey(
        serverID: "smb-nas", share: "Media", path: "Movies/Film.mkv", size: 1234,
        modifiedAt: Date(timeIntervalSince1970: 1_000))

    /// Each pair differs in one field alone. The server, share and path keep two files apart; the
    /// size and modification date make an edited file a new entry rather than a stale frame.
    @Test("keys that differ in any one field are stored under different names", arguments: [
        FileThumbnailKey(serverID: "smb-other", share: "Media", path: "Movies/Film.mkv", size: 1234, modifiedAt: Date(timeIntervalSince1970: 1_000)),
        FileThumbnailKey(serverID: "smb-nas", share: "Backups", path: "Movies/Film.mkv", size: 1234, modifiedAt: Date(timeIntervalSince1970: 1_000)),
        FileThumbnailKey(serverID: "smb-nas", share: "Media", path: "Shows/Film.mkv", size: 1234, modifiedAt: Date(timeIntervalSince1970: 1_000)),
        FileThumbnailKey(serverID: "smb-nas", share: "Media", path: "Movies/Film.mkv", size: 5678, modifiedAt: Date(timeIntervalSince1970: 1_000)),
        FileThumbnailKey(serverID: "smb-nas", share: "Media", path: "Movies/Film.mkv", size: 1234, modifiedAt: Date(timeIntervalSince1970: 9_999)),
        FileThumbnailKey(serverID: "smb-nas", share: "Media", path: "Movies/Film.mkv", size: 1234, modifiedAt: nil),
    ])
    func everyFieldNamesTheFile(other: FileThumbnailKey) {
        #expect(FileThumbnailCache.baseName(for: other) != FileThumbnailCache.baseName(for: Self.base))
    }

    @Test("a sweep deletes nothing while the cache is within its cap, and past it deletes the least recently seen until what is left is within the trim target",
          arguments: 0..<200)
    func sweepEvictsOldestToTheTarget(seed: Int) {
        var random = SeededGenerator(seed: UInt64(seed))
        let mib = Int64(1024 * 1024)
        let images = (0..<Int.random(in: 0...60, using: &random)).map { index in
            FileThumbnailCache.CachedImage(
                url: URL(filePath: "/cache/\(index).heic"),
                size: Int64.random(in: 1...(8 * mib), using: &random),
                accessed: Date(timeIntervalSince1970: Double(Int.random(in: 0...1_000_000, using: &random))))
        }
        let total = images.reduce(0) { $0 + $1.size }
        let evicted = FileThumbnailCache.evictions(of: images)
        let left = total - evicted.reduce(0) { $0 + $1.size }
        let kept = images.filter { !evicted.contains($0) }

        guard total > FileThumbnailCache.sizeCapBytes else {
            #expect(evicted == [])
            return
        }
        #expect(left <= FileThumbnailCache.trimTargetBytes)
        #expect(left + (evicted.last?.size ?? 0) > FileThumbnailCache.trimTargetBytes)
        #expect(evicted.allSatisfy { gone in kept.allSatisfy { gone.accessed <= $0.accessed } })
    }
}
