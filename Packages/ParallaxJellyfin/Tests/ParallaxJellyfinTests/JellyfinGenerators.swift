import Foundation
import JellyfinAPI
import ParallaxCore
import ParallaxCoreTestSupport

/// Server payloads for the properties, each field drawn from what a Jellyfin server really sends
/// plus the values on a rule's edge: a missing field, an empty string, a tick count under a
/// microsecond, a tag shared by two image types, a second video stream.
enum Gen {
    static func maybe<T>(_ value: T, _ random: inout SeededGenerator, nilOneIn odds: Int = 3) -> T? {
        Int.random(in: 0..<odds, using: &random) == 0 ? nil : value
    }

    static func pick<T>(_ values: [T], _ random: inout SeededGenerator) -> T {
        values.randomElement(using: &random)!
    }

    static func subset<T>(_ values: [T], _ random: inout SeededGenerator) -> [T] {
        values.filter { _ in Bool.random(using: &random) }
    }

    static func list<T>(
        _ count: ClosedRange<Int>, _ random: inout SeededGenerator, _ element: (inout SeededGenerator) -> T
    ) -> [T] {
        (0..<Int.random(in: count, using: &random)).map { _ in element(&random) }
    }

    static func date(_ random: inout SeededGenerator) -> Date {
        Date(timeIntervalSince1970: Double(Int.random(in: 0...2_000_000_000, using: &random)))
    }

    static let names = ["The Matrix", "Breaking Bad", "", " ", "千と千尋", "Season 1", "Pilot"]

    /// 100 ns ticks: zero, under a microsecond, exactly one, just past it, and real runtimes.
    static func ticks(_ random: inout SeededGenerator) -> Int {
        pick([0, 1, 9, 10, 11, 34_020_000_000, 81_780_000_000], &random)
            + Int.random(in: 0...1, using: &random) * Int.random(in: 0...99_999_999_999, using: &random)
    }

    // MARK: - Items

    static let itemKinds: [BaseItemKind?] = [.movie, .series, .season, .episode, .boxSet, .folder, .audio, .collectionFolder, .video, nil]

    /// Keys a server writes into `ImageTags`, with spellings the mapper must not read.
    static let imageTagKeys = ["Primary", "Logo", "Thumb", "Banner", "Art", "Disc", "primary", "Backdrop"]

    static func tag(_ random: inout SeededGenerator) -> String {
        "t\(Int.random(in: 0...40, using: &random))"
    }

    /// Hashes per image type over `tags`, some sharing a tag across types and some for tags the
    /// item does not carry, or no container at all.
    static func blurHashes(for tags: [String], _ random: inout SeededGenerator) -> ImageBlurHashes? {
        guard Int.random(in: 0..<4, using: &random) != 0 else { return nil }
        let pool = tags + ["stray", "shared"]
        func map(_ random: inout SeededGenerator) -> [String: String]? {
            guard Bool.random(using: &random) else { return nil }
            let keys = subset(pool, &random)
            return Dictionary(keys.map { ($0, "L\($0)\(Int.random(in: 0...9, using: &random))") }, uniquingKeysWith: { $1 })
        }
        return ImageBlurHashes(
            art: map(&random), backdrop: map(&random), banner: map(&random), box: map(&random),
            boxRear: map(&random), chapter: map(&random), disc: map(&random), logo: map(&random),
            menu: map(&random), primary: map(&random), profile: map(&random), screenshot: map(&random),
            thumb: map(&random)
        )
    }

    static func userData(_ random: inout SeededGenerator) -> UserItemDataDto {
        UserItemDataDto(
            isFavorite: maybe(Bool.random(using: &random), &random),
            isPlayed: maybe(Bool.random(using: &random), &random),
            key: "k",
            lastPlayedDate: maybe(date(&random), &random),
            playCount: maybe(Int.random(in: 0...9, using: &random), &random),
            playbackPositionTicks: maybe(ticks(&random), &random)
        )
    }

    static func stream(_ random: inout SeededGenerator) -> MediaStream {
        var stream = MediaStream()
        stream.type = pick([.video, .audio, .subtitle, .embeddedImage, nil], &random)
        stream.width = maybe(pick([720, 1920, 3840], &random), &random)
        stream.height = maybe(pick([480, 1080, 2160], &random), &random)
        stream.videoRangeType = maybe(pick(VideoRangeType.allCases, &random), &random)
        return stream
    }

    static func chapter(_ random: inout SeededGenerator) -> ChapterInfo {
        var chapter = ChapterInfo()
        chapter.name = maybe(pick(["Opening", "Act 2", ""], &random), &random)
        chapter.startPositionTicks = maybe(ticks(&random), &random, nilOneIn: 4)
        chapter.imageTag = maybe(pick(["9f2c41", "a0"], &random), &random)
        return chapter
    }

    /// Credits with a person listed twice, a nameless one, and untyped ones.
    static func person(_ random: inout SeededGenerator) -> BaseItemPerson {
        BaseItemPerson(
            name: maybe(pick(["Lana Wachowski", "Keanu Reeves", "Carrie-Anne Moss"], &random), &random, nilOneIn: 5),
            type: maybe(pick([PersonKind.director, .actor, .writer], &random), &random, nilOneIn: 5)
        )
    }

    static func itemDto(_ random: inout SeededGenerator) -> BaseItemDto {
        var dto = BaseItemDto()
        dto.type = pick(itemKinds, &random)
        dto.id = maybe("i\(Int.random(in: 0...999, using: &random))", &random, nilOneIn: 6)
        dto.name = maybe(pick(names, &random), &random, nilOneIn: 6)
        dto.seriesID = maybe("s\(Int.random(in: 0...9, using: &random))", &random, nilOneIn: 6)
        dto.seasonID = maybe("se\(Int.random(in: 0...9, using: &random))", &random, nilOneIn: 6)
        dto.seriesName = maybe(pick(names, &random), &random)
        dto.overview = maybe("o", &random)
        dto.productionYear = maybe(Int.random(in: 1900...2030, using: &random), &random)
        dto.runTimeTicks = maybe(ticks(&random), &random)
        dto.communityRating = maybe(Float(Int.random(in: 0...100, using: &random)) / 10, &random)
        dto.officialRating = maybe(pick(["R", "TV-MA", ""], &random), &random)
        dto.status = maybe(pick(["Ended", "Continuing"], &random), &random)
        dto.genres = maybe(subset(["Action", "Drama", "Crime"], &random), &random)
        dto.indexNumber = maybe(pick([0, 1, 2, 12], &random), &random)
        dto.parentIndexNumber = maybe(pick([0, 1, 2], &random), &random)
        dto.childCount = maybe(Int.random(in: 0...30, using: &random), &random)
        dto.dateCreated = maybe(date(&random), &random)
        dto.collectionType = maybe(pick(CollectionType.allCases, &random), &random)
        let imageTags = Dictionary(subset(imageTagKeys, &random).map { ($0, tag(&random)) }, uniquingKeysWith: { $1 })
        dto.imageTags = maybe(imageTags, &random, nilOneIn: 5)
        let backdrops = list(0...3, &random, tag)
        dto.backdropImageTags = maybe(backdrops, &random)
        dto.imageBlurHashes = blurHashes(for: Array(imageTags.values) + backdrops, &random)
        dto.seriesPrimaryImageTag = maybe(tag(&random), &random)
        dto.seriesThumbImageTag = maybe(tag(&random), &random)
        dto.parentPrimaryImageItemID = maybe("pp\(Int.random(in: 0...9, using: &random))", &random)
        dto.parentPrimaryImageTag = maybe(tag(&random), &random)
        dto.parentThumbItemID = maybe("pt\(Int.random(in: 0...9, using: &random))", &random)
        dto.parentThumbImageTag = maybe(tag(&random), &random)
        dto.userData = maybe(userData(&random), &random)
        dto.hasSubtitles = maybe(Bool.random(using: &random), &random)
        dto.mediaStreams = maybe(list(0...3, &random, stream), &random, nilOneIn: 5)
        dto.taglines = maybe(list(0...2, &random) { pick(["Welcome to the Real World.", ""], &$0) }, &random)
        dto.studios = maybe(list(0...3, &random) { NameIDPair(name: maybe(pick(["Warner Bros.", "AMC"], &$0), &$0, nilOneIn: 4)) }, &random)
        dto.people = maybe(list(0...6, &random, person), &random, nilOneIn: 5)
        dto.chapters = maybe(list(0...5, &random, chapter), &random, nilOneIn: 5)
        return dto
    }
}

// MARK: - Home hero

extension Gen {
    /// What the hero is built from: a Latest batch, the series metadata and start episodes fetched
    /// for it, and what the user is already watching.
    struct HeroFeed {
        let latest: [Item]
        let seriesByID: [String: Series]
        let firstEpisodes: [String: Episode]
        let limit: Int
        let continueWatching: [Item]

        func episodes(of series: ItemID) -> [Episode] {
            latest.compactMap { if case .episode(let episode) = $0, episode.seriesID == series { episode } else { nil } }
        }

        func watchingEpisode(of series: ItemID) -> Episode? {
            continueWatching.lazy.compactMap { if case .episode(let episode) = $0, episode.seriesID == series { episode } else { nil } }.first
        }
    }

    static let heroBase = Date(timeIntervalSince1970: 1_700_000_000)

    /// Dates at, just inside and just outside a day of each other, and far apart.
    static func heroDate(_ random: inout SeededGenerator) -> Date {
        let day: TimeInterval = 24 * 60 * 60
        let offset = pick([0, 1, day - 1, day, day + 1, 2 * day, 100 * day, Double(Int.random(in: 0...300_000, using: &random))], &random)
        return heroBase.addingTimeInterval(Bool.random(using: &random) ? offset : -offset)
    }

    static func heroProgress(_ random: inout SeededGenerator) -> UserItemData {
        UserItemData(played: Int.random(in: 0..<4, using: &random) == 0,
                     playbackPositionTicks: pick([0, 5_000_000_000], &random), playCount: 0, isFavorite: false)
    }

    static func heroEpisode(
        id: String, seriesID: String, season: Int?, index: Int?, date: Date?, _ random: inout SeededGenerator
    ) -> Episode {
        Episode(
            id: ItemID(rawValue: id), seriesID: ItemID(rawValue: seriesID), seasonID: ItemID(rawValue: "\(seriesID)-\(season ?? 0)"),
            name: "Episode", seriesName: nil, indexNumber: index, parentIndexNumber: season, overview: nil,
            runtime: .seconds(2_700), primaryTag: nil, dateAdded: date, userData: heroProgress(&random)
        )
    }

    static func heroMovie(id: String, date: Date?, _ random: inout SeededGenerator) -> Movie {
        Movie(
            id: ItemID(rawValue: id), title: "Movie", overview: nil, year: nil, runtime: .seconds(6_000),
            communityRating: nil, officialRating: nil, genres: [], primaryTag: nil, backdropTags: [],
            logoTag: nil, thumbTag: nil, dateAdded: date, userData: heroProgress(&random)
        )
    }

    static func heroSeries(_ id: String, _ random: inout SeededGenerator) -> Series {
        Series(
            id: ItemID(rawValue: id), title: "Series", overview: nil, year: nil, status: nil,
            communityRating: nil, officialRating: nil, genres: [], primaryTag: nil, backdropTags: [],
            logoTag: nil, thumbTag: nil, bannerTag: nil, dateAdded: maybe(heroDate(&random), &random),
            userData: heroProgress(&random)
        )
    }

    /// A Continue Watching row: a movie that may be in the batch, or an episode one before, a
    /// season before, several before, level with, or unnumbered against an episode in the batch.
    static func watching(near batch: [Episode], _ random: inout SeededGenerator) -> Item {
        guard Int.random(in: 0..<3, using: &random) != 0 else {
            return .movie(heroMovie(id: "m\(Int.random(in: 0...6, using: &random))", date: heroDate(&random), &random))
        }
        let near = batch.randomElement(using: &random)
        let seriesID = near?.seriesID.rawValue ?? "s\(Int.random(in: 0...3, using: &random))"
        let season = near?.parentIndexNumber ?? 1
        let index = near?.indexNumber ?? 1
        let position: (Int?, Int?) = pick([
            (season, index - 1), (season - 1, 9), (season, index - 5), (nil, index - 1), (season, nil), (season, index),
        ], &random)
        return .episode(heroEpisode(id: "cw\(Int.random(in: 0...999, using: &random))", seriesID: seriesID,
                                    season: position.0, index: position.1, date: heroDate(&random), &random))
    }

    static func heroFeed(_ random: inout SeededGenerator) -> HeroFeed {
        let seriesIDs = ["s0", "s1", "s2", "s3"]
        let episodes = (0..<Int.random(in: 0...12, using: &random)).map { number in
            heroEpisode(
                id: "e\(number)", seriesID: pick(seriesIDs, &random),
                season: maybe(pick([0, 1, 2, 3], &random), &random, nilOneIn: 6),
                index: maybe(Int.random(in: 1...12, using: &random), &random, nilOneIn: 6),
                date: maybe(heroDate(&random), &random, nilOneIn: 8), &random
            )
        }
        let movies = (0..<Int.random(in: 0...5, using: &random)).map { number in
            heroMovie(id: "m\(number)", date: maybe(heroDate(&random), &random, nilOneIn: 5), &random)
        }
        let seriesRows = list(0...2, &random) { Item.series(heroSeries(pick(seriesIDs, &$0), &$0)) }
        let latest = (episodes.map(Item.episode) + movies.map(Item.movie) + seriesRows).shuffled(using: &random)
        return HeroFeed(
            latest: latest,
            seriesByID: Dictionary(uniqueKeysWithValues: subset(seriesIDs, &random).map { ($0, heroSeries($0, &random)) }),
            firstEpisodes: Dictionary(uniqueKeysWithValues: subset(seriesIDs, &random).map {
                ($0, heroEpisode(id: "first-\($0)", seriesID: $0, season: 1, index: 1, date: maybe(heroDate(&random), &random), &random))
            }),
            limit: Int.random(in: 0...8, using: &random),
            continueWatching: list(0...4, &random) { watching(near: episodes, &$0) }
        )
    }
}

// MARK: - Playback

extension Gen {
    /// What a device probe reports: any containers and codecs, with and without HLS, AV1 and
    /// 10-bit H.264, every HDR combination, and resolutions and bitrates at and around the usual.
    static func capabilities(_ random: inout SeededGenerator) -> DeviceCapabilities {
        DeviceCapabilities(
            avPlayer: AVPlayerSupport(
                containers: Set(subset(Container.allCases, &random)),
                videoCodecs: Set(subset(VideoCodec.allCases, &random)),
                audioCodecs: Set(subset(AudioCodec.allCases, &random)),
                decodesH264High10: Bool.random(using: &random)
            ),
            hdr: pick([.none, .hdr10, .dolbyVision, [.hdr10, .dolbyVision]], &random),
            maxResolution: pick([Resolution(width: 1, height: 1), Resolution(width: 1280, height: 720),
                                 Resolution(width: 1920, height: 1080), .uhd4K, Resolution(width: 7680, height: 4320)], &random),
            maxBitrate: Bitrate(rawValue: pick([0, 1, 8_000_000, 120_000_000, Int64(Int32.max) + 1], &random)),
            preferredSubtitleFormats: subset(SubtitleFormat.allCases, &random).shuffled(using: &random)
        )
    }

    static let deviceIDs: [String?] = ["dev-1", "dev-2", "DEV-1", "dev-1 ", "", nil]

    /// A `GET /Sessions` answer: this device and others, idle or transcoding, with flags the server
    /// may leave out.
    static func sessions(_ random: inout SeededGenerator) -> [SessionInfoDto] {
        list(0...5, &random) { random in
            var session = SessionInfoDto()
            session.deviceID = pick(deviceIDs, &random)
            session.transcodingInfo = maybe(TranscodingInfo(
                audioCodec: maybe(pick(["aac", "eac3", "flac"], &random), &random),
                isAudioDirect: maybe(Bool.random(using: &random), &random),
                isVideoDirect: maybe(Bool.random(using: &random), &random),
                transcodeReasons: maybe(subset(TranscodeReason.allCases, &random).shuffled(using: &random), &random),
                videoCodec: maybe(pick(["h264", "hevc", "av1"], &random), &random)
            ), &random)
            return session
        }
    }
}
