import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxTestPolling
import Testing

// Package-side copies of the app test target's `SharedFixtures` builders these suites need. The
// app-hosted bundle cannot link a test-support product without duplicating the packages it hosts,
// so the two targets keep their own.

func makeSession(_ id: String, name: String? = nil) -> Session {
    Session(
        id: ServerID(rawValue: id),
        data: JellyfinServerData(
            serverURL: URL(string: "https://\(id).example.test")!,
            serverName: name ?? "Server \(id)",
            user: UserSnapshot(id: "user-\(id)", name: "User", serverLastUpdatedAt: nil)
        ),
        accessToken: "token-\(id)"
    )
}

/// `makeSession` wrapped as a `LibrarySource` — the shape the cross-server merge surfaces take.
func makeJellyfinSource(_ id: String, name: String? = nil) -> LibrarySource {
    .jellyfin(makeSession(id, name: name))
}

var testJellyfinSource: MediaSourceID { .jellyfin(ServerID(rawValue: "test-server")) }

/// A `Movie` with every field a suite might vary exposed and the rest left empty. `title`
/// defaults to the id, which is what the merge/ordering suites assert on.
func makeMovie(
    _ id: String,
    title: String? = nil,
    year: Int? = nil,
    runtime: Duration? = nil,
    played: Bool = false,
    positionTicks: Int64 = 0,
    playCount: Int = 0,
    isFavorite: Bool = false,
    lastPlayed: Date? = nil,
    dateAdded: Date? = nil
) -> Movie {
    Movie(
        id: ItemID(rawValue: id), title: title ?? id, overview: nil, year: year, runtime: runtime,
        communityRating: nil, officialRating: nil, genres: [],
        primaryTag: nil, backdropTags: [], logoTag: nil, thumbTag: nil,
        dateAdded: dateAdded,
        userData: UserItemData(
            played: played,
            playbackPositionTicks: positionTicks,
            playCount: playCount,
            isFavorite: isFavorite,
            lastPlayedDate: lastPlayed
        )
    )
}

/// `makeMovie` boxed as an `Item` — the form grids, pages and merges consume.
func makeMovieItem(
    _ id: String,
    title: String? = nil,
    played: Bool = false,
    positionTicks: Int64 = 0,
    playCount: Int = 0,
    isFavorite: Bool = false,
    lastPlayed: Date? = nil,
    dateAdded: Date? = nil
) -> Item {
    .movie(makeMovie(
        id, title: title, played: played, positionTicks: positionTicks, playCount: playCount,
        isFavorite: isFavorite, lastPlayed: lastPlayed, dateAdded: dateAdded
    ))
}

/// A `Series` with only the fields the aggregation suites read; `title` defaults to the id.
func makeSeries(
    _ id: String,
    title: String? = nil,
    isFavorite: Bool = false
) -> Series {
    Series(
        id: ItemID(rawValue: id), title: title ?? id, overview: nil, year: nil, status: nil,
        communityRating: nil, officialRating: nil, genres: [],
        primaryTag: nil, backdropTags: [], logoTag: nil, thumbTag: nil, bannerTag: nil,
        userData: UserItemData(played: false, playbackPositionTicks: 0, playCount: 0, isFavorite: isFavorite)
    )
}

/// An `Episode` with only the fields the aggregation suites read; `name` defaults to the id.
/// `season`/`index`/`positionTicks` stay nil/zero for the suites that don't care — the play-CTA
/// suites vary them, because "Resume S3 E1" and the resume-vs-play decision are derived from
/// exactly those three fields.
func makeEpisode(
    _ id: String,
    name: String? = nil,
    seriesID: String = "series",
    season: Int? = nil,
    index: Int? = nil,
    played: Bool = false,
    positionTicks: Int64 = 0,
    isFavorite: Bool = false
) -> Episode {
    Episode(
        id: ItemID(rawValue: id), seriesID: ItemID(rawValue: seriesID),
        seasonID: ItemID(rawValue: "\(seriesID)-s1"), name: name ?? id,
        seriesName: nil, indexNumber: index, parentIndexNumber: season,
        overview: nil, runtime: nil, primaryTag: nil,
        userData: UserItemData(
            played: played,
            playbackPositionTicks: positionTicks,
            playCount: played ? 1 : 0,
            isFavorite: isFavorite
        )
    )
}

func makeSMBServerData(
    host: String = "nas.local",
    username: String = "alice",
    domain: String = "WORKGROUP",
    shares: [String] = ["Media"]
) -> SMBServerData {
    SMBServerData(host: host, username: username, domain: domain, shares: shares)
}

/// `data` under the id `ServerStore.addFileServer` gives it.
func makeSMBRef(_ data: SMBServerData = makeSMBServerData()) -> FileServerRef {
    FileServerRef(id: ServerStore.smbServerID(host: data.host), data: .smb(data))
}

/// Waits for `condition` and records an issue at the caller's line if it never holds, so a later
/// `#expect` can't fail for the wrong reason. Polls under `Ceiling`: the limit is a hang detector,
/// never part of the claim. Runs on
/// the caller's actor, so a main-actor condition stays isolated and actor state can be awaited.
func waitUntil(
    _ comment: Comment = "the awaited condition never held",
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async {
    let held = (try? await Ceiling.poll(.seconds(10)) { await condition() }) ?? false
    if !held { Issue.record(comment, sourceLocation: sourceLocation) }
}
