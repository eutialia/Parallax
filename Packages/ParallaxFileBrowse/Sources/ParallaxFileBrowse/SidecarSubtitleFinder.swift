import Foundation

// NOTE: `.sub` sidecar files are intentionally out of scope — they require a sibling `.idx`
// index file to function. Implement as a follow-up once the player can handle dual-file subs.

/// A subtitle file found beside a video.
public struct SidecarSubtitle: Sendable, Hashable {
    /// Human-readable track label. A recovered language/qualifier tag (e.g. `"en"`, `"en.forced"`,
    /// `"jptc"`), the differing release group, an `"epNN"` anchor, or `"Default"` when nothing
    /// distinguishes the sub. Language tags are lowercased; `"Default"` is the literal fallback.
    public let label: String

    /// The file, relative to the share.
    public let path: String

    public init(label: String, path: String) {
        self.label = label
        self.path = path
    }
}

/// Finds the subtitle files beside a video by comparing sibling filenames.
///
/// All filename-matching logic lives in `SubtitleMatcher` (pure, transport-agnostic, unit-tested in
/// isolation). This type owns only the listing: list one directory level, count videos to decide
/// the lonely-video fallback, then ask the matcher for each subtitle sibling's label.
///
/// Recognised subtitle extensions: `srt`, `ass`, `ssa`, `vtt`.
public struct SidecarSubtitleFinder: Sendable {

    static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt"]

    private let share: any FileShare

    public init(share: any FileShare) {
        self.share = share
    }

    /// Returns subtitle matches for `videoName` found in `path` (one directory level only).
    ///
    /// - Parameters:
    ///   - videoName: Basename of the video file, e.g. `"Movie.mkv"`.
    ///   - path: The folder, relative to the share, e.g. `"Movies"`.
    public func subtitles(for videoName: String, in path: String) async throws -> [SidecarSubtitle] {
        let allEntries = try await share.list(path)
        return Self.subtitles(for: videoName, in: path, entries: allEntries)
    }

    /// Matches sidecar subtitles for `videoName` against an already-fetched directory listing for
    /// `path`, avoiding a second directory round trip when the caller just browsed the folder.
    public static func subtitles(
        for videoName: String,
        in path: String,
        entries allEntries: [FileEntry]
    ) -> [SidecarSubtitle] {
        let folder = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        let video = SubtitleMatcher.NameModel(filename: videoName)

        // Lonely-video tier: enabled only when exactly one video file is present in this directory.
        // A many-video season folder disables the fallback so it can't cross-attach. Counted per raw
        // entry (a listing never repeats a name) — no case-folding, so two case-distinct videos read
        // as two, keeping the guard-suspending fallback off.
        let videos = allEntries.filter(FileSource.isMediaFile).map { SubtitleMatcher.NameModel(filename: $0.name) }
        let lonelyVideo = videos.count == 1

        var matches: [SidecarSubtitle] = []
        for entry in allEntries {
            guard !entry.isDirectory else { continue }
            let ext = (entry.name as NSString).pathExtension.lowercased()
            guard Self.subtitleExtensions.contains(ext) else { continue }

            let sub = SubtitleMatcher.NameModel(filename: entry.name)
            // "Toy.Story.2.en.srt" begins with "Toy.Story" too, but belongs to "Toy.Story.2.1080p.mkv".
            if sub.extends(video), videos.contains(where: { $0.sharedWords(with: sub) > video.words.count }) { continue }
            guard let label = SubtitleMatcher.label(forSub: sub, video: video, lonelyVideo: lonelyVideo) else { continue }

            matches.append(SidecarSubtitle(label: label, path: folder.isEmpty ? entry.name : "\(folder)/\(entry.name)"))
        }
        return matches
    }
}
