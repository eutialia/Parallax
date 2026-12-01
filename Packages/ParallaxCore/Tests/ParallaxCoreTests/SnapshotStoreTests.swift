import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

@Suite("SnapshotStore")
struct SnapshotStoreTests {
    /// Runs `body` against a store rooted in a throwaway directory, then deletes it. Nothing here
    /// may touch the real Application Support container — a test that wiped it would take the
    /// user's cached Home feed with it.
    private func withStore(_ body: (SnapshotStore, URL) async throws -> Void) async throws {
        let container = URL.temporaryDirectory.appending(
            path: "snapshot-store-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: container) }
        try await body(SnapshotStore(container: container), container)
    }

    private func homeFeed(title: String = "Inception") -> HomeFeedSnapshot {
        HomeFeedSnapshot(
            hero: [
                HomeHeroFeedEntry(
                    presentation: .movie(LibraryFixtures.movie(title: title)),
                    playTarget: .movie(LibraryFixtures.movie(title: title)),
                    eyebrow: .newlyAdded
                ),
            ],
            continueWatching: [.episode(LibraryFixtures.episode())],
            nextUp: [.series(LibraryFixtures.series())]
        )
    }

    @Test("a server reads only its own snapshot")
    func snapshotsArePerServer() async throws {
        try await withStore { store, _ in
            await store.setHomeFeed(homeFeed(title: "A"), forServerID: "server-a")
            await store.setHomeFeed(homeFeed(title: "B"), forServerID: "server-b")
            #expect(await store.homeFeed(forServerID: "server-a") == homeFeed(title: "A"))
            #expect(await store.homeFeed(forServerID: "server-b") == homeFeed(title: "B"))
            #expect(await store.homeFeed(forServerID: "server-c") == nil)
        }
    }

    @Test("an unwritten kind reads as nil, not as an error")
    func missingSnapshot() async throws {
        try await withStore { store, _ in
            #expect(await store.homeFeed(forServerID: "server-a") == nil)
            #expect(await store.libraries(forServerID: "server-a") == nil)
        }
    }

    /// An older build's files sit beside the current version's directory, and the store's first
    /// touch of disk removes them rather than leaving a retired schema on the device forever.
    @Test("a snapshot is filed under its schema version, and one filed under an older version is invisible and pruned")
    func schemaVersionMismatch() async throws {
        try await withStore { store, container in
            await store.setHomeFeed(homeFeed(), forServerID: "server-a")
            let current = try snapshotFile(.homeFeed, in: container)
            #expect(current.pathComponents.suffix(3) == ["v\(SnapshotStore.schemaVersion)", "home-feed", "\(Data("server-a".utf8).sha256Hex).json"])
            let old = container.appending(path: "v\(SnapshotStore.schemaVersion - 1)", directoryHint: .isDirectory)
            let oldFile = old.appending(path: "home-feed/\(current.lastPathComponent)")
            try FileManager.default.createDirectory(at: oldFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: current, to: oldFile)

            let reopened = SnapshotStore(container: container)
            #expect(reopened.hasCachedHomeFeed == false)
            #expect(await reopened.homeFeed(forServerID: "server-a") == nil)
            #expect(FileManager.default.fileExists(atPath: old.path(percentEncoded: false)) == false)
        }
    }

    @Test("a corrupt file is discarded and deleted rather than surfaced")
    func corruptSnapshot() async throws {
        try await withStore { store, container in
            await store.setHomeFeed(homeFeed(), forServerID: "server-a")
            let file = try #require(
                FileManager.default
                    .enumerator(at: container, includingPropertiesForKeys: nil)?
                    .compactMap { $0 as? URL }
                    .first { $0.pathExtension == "json" }
            )
            try Data("not json".utf8).write(to: file)

            #expect(await store.homeFeed(forServerID: "server-a") == nil)
            // Deleted on the failed read, so the next launch doesn't pay to decode it again — and
            // the presence probe stops promising content that can't be shown.
            #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
            #expect(!store.hasCachedHomeFeed)
        }
    }

    @Test("a payload that no longer decodes as its declared type reads as nil")
    func shapeDrift() async throws {
        try await withStore { store, _ in
            await store.save(["not", "a", "feed"], kind: .homeFeed, serverID: "server-a")
            #expect(await store.homeFeed(forServerID: "server-a") == nil)
        }
    }

    @Test("removing a server drops every kind it held, and only that server's")
    func removePerServer() async throws {
        try await withStore { store, _ in
            await store.setHomeFeed(homeFeed(), forServerID: "server-a")
            await store.setLibraries([LibraryFixtures.collection()], forServerID: "server-a")
            await store.setHomeFeed(homeFeed(), forServerID: "server-b")

            await store.removeSnapshots(forServerID: "server-a")

            #expect(await store.homeFeed(forServerID: "server-a") == nil)
            #expect(await store.libraries(forServerID: "server-a") == nil)
            #expect(await store.homeFeed(forServerID: "server-b") != nil)
        }
    }

    @Test("the presence probe answers before and after a write, per kind")
    func presenceProbe() async throws {
        try await withStore { store, _ in
            #expect(!store.hasCachedHomeFeed)

            await store.setHomeFeed(homeFeed(), forServerID: "server-a")

            #expect(store.hasCachedHomeFeed)
            // Kinds are independent — a cached library list is not a cached Home feed.
            #expect(!store.hasAnySnapshot(kind: .libraries))

            await store.removeSnapshots(forServerID: "server-a")
            #expect(!store.hasCachedHomeFeed)
        }
    }

    @Test("a rewrite replaces the previous payload rather than appending to it")
    func overwrite() async throws {
        try await withStore { store, _ in
            await store.setHomeFeed(homeFeed(title: "First"), forServerID: "server-a")
            await store.setHomeFeed(homeFeed(title: "Second"), forServerID: "server-a")
            #expect(await store.homeFeed(forServerID: "server-a") == homeFeed(title: "Second"))
        }
    }

    @Test("server ids that aren't safe file names still round-trip distinctly")
    func hostileServerIDs() async throws {
        try await withStore { store, _ in
            await store.setHomeFeed(homeFeed(title: "slash"), forServerID: "smb-/nas/media")
            await store.setHomeFeed(homeFeed(title: "dots"), forServerID: "../../etc")
            #expect(await store.homeFeed(forServerID: "smb-/nas/media") == homeFeed(title: "slash"))
            #expect(await store.homeFeed(forServerID: "../../etc") == homeFeed(title: "dots"))
        }
    }

    /// Snapshots outlive the build that wrote them, and a synthesized round trip passes straight
    /// through a renamed field. This is today's on-disk encoding typed out by hand, every field set:
    /// a renamed, retyped or newly required field fails here instead of silently discarding every
    /// cached feed on update. Bumping `schemaVersion` is the deliberate way past it.
    @Test("today's on-disk encoding still decodes, field for field")
    func frozenEncoding() async throws {
        try await withStore { store, container in
            await store.setHomeFeed(homeFeed(), forServerID: "server-a")
            await store.setLibraries([LibraryFixtures.collection()], forServerID: "server-a")
            try Self.frozenHomeFeed.write(to: snapshotFile(.homeFeed, in: container))
            try Self.frozenLibraries.write(to: snapshotFile(.libraries, in: container))

            let feed = try #require(await store.homeFeed(forServerID: "server-a"))
            let libraries = try #require(await store.libraries(forServerID: "server-a"))
            #expect(try jsonObject(JSONEncoder().encode(feed)) == jsonObject(Self.frozenHomeFeed))
            #expect(try jsonObject(JSONEncoder().encode(libraries)) == jsonObject(Self.frozenLibraries))
        }
    }

    private func snapshotFile(_ kind: SnapshotKind, in container: URL) throws -> URL {
        try #require(
            FileManager.default
                .enumerator(at: container, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }
                .first { $0.pathExtension == "json" && $0.deletingLastPathComponent().lastPathComponent == kind.rawValue }
        )
    }

    private func jsonObject(_ data: Data) throws -> NSObject {
        try #require(JSONSerialization.jsonObject(with: data) as? NSObject)
    }

    private static let frozenUserData = """
        {"played":false,"playbackPositionTicks":6000000000,"playCount":1,"isFavorite":true,"lastPlayedDate":800000000}
        """

    private static let frozenHomeFeed = Data("""
        {"hero":[{"eyebrow":"NEW EPISODE AVAILABLE",
        "presentation":{"series":{"_0":{"id":"s1","title":"Show","overview":"o","year":2024,"status":"Continuing",
        "communityRating":8.5,"officialRating":"TV-14","genres":["Drama"],"primaryTag":"sp","backdropTags":["sb"],
        "logoTag":"sl","thumbTag":"st","bannerTag":"sn","dateAdded":790000000,"userData":\(frozenUserData),
        "blurHashes":["sp","LEHV6n"]}}},
        "playTarget":{"episode":{"_0":{"id":"e1","seriesID":"s1","seasonID":"sea1","name":"Pilot","seriesName":"Show",
        "indexNumber":1,"parentIndexNumber":1,"overview":"o","runtime":[0,3000000000000000000],"primaryTag":"ep",
        "seasonImageRef":{"itemID":"sea1","kind":{"primary":{}},"tag":"sea-p","blurHash":"LKO2"},
        "seriesImageRef":{"itemID":"s1","kind":{"backdrop":{"index":0}},"tag":"sb","blurHash":"LKO3"},
        "dateAdded":795000000,"userData":\(frozenUserData),"blurHashes":["ep","LEHV6o"]}}}}],
        "continueWatching":[{"movie":{"_0":{"id":"m1","title":"Film","overview":"o","year":2023,
        "runtime":[0,3000000000000000000],"communityRating":7.5,"officialRating":"PG-13","genres":["Action"],
        "primaryTag":"mp","backdropTags":["mb"],"logoTag":"ml","thumbTag":"mt","dateAdded":780000000,
        "userData":\(frozenUserData),"width":3840,"height":2160,"videoRangeType":"DOVI","hasSubtitles":true,
        "size":4000000000,"blurHashes":["mp","LEHV6p"]}}}],
        "nextUp":[]}
        """.utf8)

    private static let frozenLibraries = Data("""
        [{"id":"c1","name":"Shows","collectionType":{"other":{"_0":"homevideos"}},"primaryTag":"cp","blurHashes":["cp","LEHV6q"]}]
        """.utf8)
}
