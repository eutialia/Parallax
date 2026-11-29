import Foundation
import Testing
import ParallaxCore
import ParallaxFileBrowse

@Suite("FileSource")
struct SMBFileSourceTests {

    // MARK: - Media filter

    struct FilterCase: Sendable, CustomTestStringConvertible {
        let name: String
        let entries: [FileEntry]
        let expected: [String]
        var testDescription: String { name }
    }

    static let filterCases: [FilterCase] = [
        .init(name: "non-media siblings and folders excluded",
              entries: [SMBEntry.file("A.mkv"), SMBEntry.file("B.mp4"), SMBEntry.file("poster.jpg"),
                        SMBEntry.file("readme.txt"), SMBEntry.dir("Season 1")],
              expected: ["A.mkv", "B.mp4"]),
        .init(name: "a directory with a media extension is still a directory",
              entries: [SMBEntry.dir("FakeDir.mkv"), SMBEntry.file("Real.m4v")],
              expected: ["Real.m4v"]),
        .init(name: "zero-byte media (an interrupted download's stub) is dropped",
              entries: [SMBEntry.file("Complete.mkv"), SMBEntry.file("Stub.mkv", size: 0)],
              expected: ["Complete.mkv"]),
        .init(name: "extension matching is case-insensitive",
              entries: [SMBEntry.file("Movie.MKV"), SMBEntry.file("Film.Mp4")],
              expected: ["Movie.MKV", "Film.Mp4"]),
        .init(name: "temp-suffix partials never reach the grid",
              entries: [SMBEntry.file("Film.mkv.part"), SMBEntry.file("Film.mkv.crdownload"),
                        SMBEntry.file("Film.mkv.!qB"), SMBEntry.file("Film.mkv")],
              expected: ["Film.mkv"]),
        .init(name: "an extensionless file is not media",
              entries: [SMBEntry.file("README"), SMBEntry.file("Film.avi")],
              expected: ["Film.avi"]),
    ]

    @Test("browse keeps only playable media", arguments: filterCases)
    func browseMediaFilter(_ testCase: FilterCase) async throws {
        let listing = try await makeFileSource(testCase.entries).browse(in: "")
        #expect(Set(listing.media.map(\.id)) == Set(testCase.expected.map { ItemID(rawValue: "Media:\($0)") }))
    }

    // MARK: - ItemID codec

    @Test("decodeItemID round-trips itemID(share:path:)",
          arguments: ["Media", "Sci-Fi: Classics", "50% off", "a%3Ab:c%25"],
          ["Movies/Film.mkv", "Film.mkv", "A/B/C/Deep Film.mkv", "Show?/Ep#1.mkv", "Act: One/50%.mkv"])
    func itemIDRoundTrips(_ share: String, _ path: String) throws {
        let decoded = try #require(FileSource.decodeItemID(FileSource.itemID(share: share, path: path)))
        #expect(decoded.share == share)
        #expect(decoded.path == path)
    }

    /// None of these is playable: there is no share to anchor an `smb://` URL on, or no file to open.
    @Test("decodeItemID rejects ids that can't address a file",
          arguments: ["nocolon", "Media:", ":Movies/Film.mkv", ":"])
    func decodeItemIDRejectsUnaddressable(_ raw: String) {
        #expect(FileSource.decodeItemID(ItemID(rawValue: raw)) == nil)
    }

    @Test("item(from:in:) encodes the share-relative path, title and size",
          arguments: [("Movies", "Media:Movies/Film.mkv"), ("", "Media:Film.mkv")])
    func itemEncodesPath(_ dirPath: String, _ expectedID: String) throws {
        let item = FileSource.item(from: SMBEntry.file("Film.mkv", size: 10), share: "Media", in: dirPath)

        #expect(item.id == ItemID(rawValue: expectedID))
        guard case .movie(let movie) = item else {
            Issue.record("expected .movie")
            return
        }
        #expect(movie.title == "Film", "the title is the name minus its extension")
        #expect(movie.size == 10)
    }

    // MARK: - browse

    @Test("browse partitions into folders and media, excluding non-media and zero-byte files")
    func browsePartitions() async throws {
        let source = makeFileSource([
            SMBEntry.dir("TV"), SMBEntry.dir("Movies"),
            SMBEntry.file("B.mkv", size: 5), SMBEntry.file("A.mp4", size: 5),
            SMBEntry.file("readme.txt"), SMBEntry.file("stub.mkv", size: 0),
        ])

        let listing = try await source.browse(in: "", sort: .init(field: .name, direction: .ascending))

        #expect(listing.folders.map(\.name) == ["Movies", "TV"])
        #expect(listing.media.map(\.id) == [ItemID(rawValue: "Media:A.mp4"), ItemID(rawValue: "Media:B.mkv")])
    }

    /// Folders live in their own array precisely so the grid can render them above media whatever
    /// the sort says — a newer file must never leapfrog an older folder.
    @Test("a media file newer than a folder still sorts below it")
    func browseKeepsFoldersAboveMedia() async throws {
        let source = makeFileSource([
            SMBEntry.dir("Old Folder", modified: Date(timeIntervalSince1970: 1)),
            SMBEntry.file("brand-new.mkv", size: 5, modified: Date(timeIntervalSince1970: 9_999)),
        ])

        let listing = try await source.browse(in: "", sort: .init(field: .dateModified, direction: .descending))

        #expect(listing.folders.map(\.name) == ["Old Folder"])
        #expect(listing.media.map(\.displayTitle) == ["brand-new"])
    }

    /// browse applies the requested sort to BOTH groups. The per-field comparator semantics are
    /// pinned in `SMBBrowseSortTests`; this is the wiring.
    @Test("browse applies the sort to folders and media alike",
          arguments: [(BrowseSort(field: .name, direction: .ascending), ["Alpha", "Zelda"], ["a", "z"]),
                      (BrowseSort(field: .name, direction: .descending), ["Zelda", "Alpha"], ["z", "a"])])
    func browseAppliesTheSortToBothGroups(
        _ sort: BrowseSort,
        _ expectedFolders: [String],
        _ expectedMedia: [String]
    ) async throws {
        let source = makeFileSource([
            SMBEntry.dir("Zelda"), SMBEntry.dir("Alpha"),
            SMBEntry.file("z.mkv", size: 5), SMBEntry.file("a.mkv", size: 5),
        ])

        let listing = try await source.browse(in: "", sort: sort)

        #expect(listing.folders.map(\.name) == expectedFolders)
        #expect(listing.media.map(\.displayTitle) == expectedMedia)
    }

    @Test("browse defaults to newest-created first, falling back to name A→Z with no btime")
    func browseDefaultsToNewestCreated() async throws {
        let dated = makeFileSource([
            SMBEntry.dir("Old", created: Date(timeIntervalSince1970: 100)),
            SMBEntry.dir("New", created: Date(timeIntervalSince1970: 900)),
            SMBEntry.file("old.mkv", size: 5, created: Date(timeIntervalSince1970: 100)),
            SMBEntry.file("new.mkv", size: 5, created: Date(timeIntervalSince1970: 900)),
        ])
        let datedListing = try await dated.browse(in: "")
        #expect(datedListing.folders.map(\.name) == ["New", "Old"])
        #expect(datedListing.media.map(\.displayTitle) == ["new", "old"])

        // A server that omits btime degrades to name A→Z, never to a random order.
        let undated = makeFileSource([
            SMBEntry.dir("Zelda"), SMBEntry.dir("Alpha"),
            SMBEntry.file("z.mkv", size: 5), SMBEntry.file("a.mkv", size: 5),
        ])
        let undatedListing = try await undated.browse(in: "")
        #expect(undatedListing.folders.map(\.name) == ["Alpha", "Zelda"])
        #expect(undatedListing.media.map(\.displayTitle) == ["a", "z"])
    }

    @Test("A video's artwork is the image beside it with its name: -thumb before -poster before the bare name, whatever the case, and no other image")
    func browseMatchesSidecarArtwork() async throws {
        let videos = [
            "Film.mkv", "Heat.mkv", "RAN.MKV", "Other.mkv", "Show - 01.mkv", "Show - 02.mkv", "Solo.mkv",
            "A.mkv", "B.mkv", "C.mkv",
        ]
        let images = [
            "Film.jpg", "Film-poster.png", "Film-thumb.jpg",
            "Heat.jpg", "Heat-poster.png",
            "ran.JPG",
            "Other.png", "Other.jpg",
            "Show - 02.jpg",
            "Solo 2.jpg", "Solo2.jpg", "Solo.txt", "Solo.nfo",
            "A.heic", "B.webp", "C.jpeg",
            "folder.jpg", "poster.jpg",
        ]
        let source = makeFileSource(videos.map { SMBEntry.file($0, size: 5) } + images.map { SMBEntry.file($0, size: 900) })

        let listing = try await source.browse(in: "Movies")
        let artwork = Dictionary(uniqueKeysWithValues: videos.map {
            ($0, listing.artwork[ItemID(rawValue: "Media:Movies/\($0)")]?.name)
        })

        #expect(artwork == [
            "Film.mkv": "Film-thumb.jpg",
            "Heat.mkv": "Heat-poster.png",
            "RAN.MKV": "ran.JPG",
            // Two images with one name: the first by name.
            "Other.mkv": "Other.jpg",
            "Show - 01.mkv": nil,
            "Show - 02.mkv": "Show - 02.jpg",
            "Solo.mkv": nil,
            "A.mkv": "A.heic",
            "B.mkv": "B.webp",
            "C.mkv": "C.jpeg",
        ])
        // The image's own size, which the thumbnail work is gated on.
        #expect(listing.artwork[ItemID(rawValue: "Media:Movies/Film.mkv")]?.size == 900)
    }
}
