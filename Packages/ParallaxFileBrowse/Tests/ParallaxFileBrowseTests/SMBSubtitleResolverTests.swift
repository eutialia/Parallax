import Foundation
import Testing
import ParallaxFileBrowse

/// The resolver's SMB side: directory filtering, the one-video count, path shape. Which file goes
/// with which video is `SMBSubtitleMatchingTests` and `SMBSubtitleResolverProperties`.
@Suite("SidecarSubtitleFinder")
struct SMBSubtitleResolverTests {

    @Test("every subtitle-extension sibling of the video is returned")
    func returnsEverySubtitleSibling() async throws {
        let subtitles = ["Movie.srt", "Movie.ass", "Movie.ssa", "Movie.vtt", "Movie.en.srt"]
            .map { SMBEntry.file($0) }
        // A second video keeps the lonely-video fallback off, so these attach on their own merits.
        let videos = [SMBEntry.file("Movie.mkv"), SMBEntry.file("Decoy.mkv")]

        let matches = try await makeSubtitleResolver(videos + subtitles)
            .subtitles(for: "Movie.mkv", in: "Movies")

        #expect(Set(matches.map(\.fileName)) == Set(subtitles.map(\.name)))
    }

    /// `.sub` is deliberately out of scope (it needs a sibling `.idx`), and non-subtitle siblings
    /// must never be offered as tracks.
    @Test("non-subtitle siblings are never returned", arguments: ["Movie.sub", "Movie.txt", "Movie.nfo", "Movie.jpg"])
    func nonSubtitleExtensionsIgnored(_ name: String) async throws {
        let matches = try await makeSubtitleResolver([SMBEntry.file("Movie.mkv"), SMBEntry.file(name)])
            .subtitles(for: "Movie.mkv", in: "Movies")
        #expect(matches.isEmpty)
    }

    @Test("a directory named like a subtitle is skipped")
    func directoryExcluded() async throws {
        let matches = try await makeSubtitleResolver([
            SMBEntry.dir("Movie.srt"),
            SMBEntry.file("Movie.vtt"),
        ]).subtitles(for: "Movie.mkv", in: "Movies")

        #expect(matches.map(\.fileName) == ["Movie.vtt"])
    }

    /// The count that switches the fallback on is per media-typed entry, and it deliberately counts
    /// zero-byte stubs too: a stub beside one real video reads as two videos, keeping the loose
    /// cross-attach OFF rather than letting a grid concern flip subtitle matching.
    @Test("the lonely-video fallback keys off the video count, stubs included and folders not")
    func lonelyVideoFallbackCountsStubs() async throws {
        let lonely = try await makeSubtitleResolver([
            SMBEntry.file("Standalone.Film.1080p.mkv"),
            SMBEntry.file("some_random_subs.srt"),
        ]).subtitles(for: "Standalone.Film.1080p.mkv", in: "Movies")
        #expect(lonely.map(\.label) == ["Default"], "one video → any sibling subtitle attaches")

        let withStub = try await makeSubtitleResolver([
            SMBEntry.file("Standalone.Film.1080p.mkv"),
            SMBEntry.file("Interrupted.mkv", size: 0),
            SMBEntry.file("some_random_subs.srt"),
        ]).subtitles(for: "Standalone.Film.1080p.mkv", in: "Movies")
        #expect(withStub.isEmpty, "a zero-byte stub still counts as a video — no loose attach")

        let besideAFolder = try await makeSubtitleResolver([
            SMBEntry.file("Standalone.Film.1080p.mkv"),
            SMBEntry.dir("Behind the Scenes.mkv"),
            SMBEntry.file("some_random_subs.srt"),
        ]).subtitles(for: "Standalone.Film.1080p.mkv", in: "Movies")
        #expect(besideAFolder.map(\.label) == ["Default"], "a folder named like a video is not a video")
    }

    @Test("a season folder returns only the requested episode's subtitle")
    func seasonFolderEpisodeIsolation() async throws {
        let matches = try await makeSubtitleResolver([
            SMBEntry.file("[Grp] Show [01][1080p].mkv"),
            SMBEntry.file("[Grp] Show [02][1080p].mkv"),
            SMBEntry.file("[Grp] Show [01][1080p].chs.ass"),
            SMBEntry.file("[Grp] Show [02][1080p].chs.ass"),
        ]).subtitles(for: "[Grp] Show [01][1080p].mkv", in: "Movies")

        #expect(matches.map(\.fileName) == ["[Grp] Show [01][1080p].chs.ass"])
        #expect(matches.map(\.label) == ["chs"])
    }

    @Test("a subtitle's path is the folder's path and its name")
    func pathShape() async throws {
        let matches = try await makeSubtitleResolver([SMBEntry.file("Movie.en.srt")])
            .subtitles(for: "Movie.mkv", in: "/Movies/")
        #expect(matches.map(\.path) == ["Movies/Movie.en.srt"])
    }
}
