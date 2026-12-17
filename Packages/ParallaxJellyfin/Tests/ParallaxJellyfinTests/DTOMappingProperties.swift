import Foundation
import JellyfinAPI
import ParallaxCore
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxJellyfin

@Suite("What a server item maps to")
struct DTOMappingProperties {
    private static let cases = 800

    private static func items(seed: UInt64) -> [BaseItemDto] {
        var random = SeededGenerator(seed: seed)
        return (0..<cases).map { _ in Gen.itemDto(&random) }
    }

    /// A duration read from 100 ns ticks keeps every whole microsecond and nothing finer.
    private static func isTicks(_ duration: Duration?, _ ticks: Int?) -> Bool {
        switch (duration, ticks) {
        case (nil, nil): true
        case let (duration?, ticks?):
            duration <= .nanoseconds(ticks * 100) && .nanoseconds(ticks * 100) < duration + .microseconds(1)
                && duration.components.attoseconds % 1_000_000_000_000 == 0
        default: false
        }
    }

    private static func tag(_ dto: BaseItemDto, _ key: String) -> ImageTag? {
        dto.imageTags?[key].map(ImageTag.init(rawValue:))
    }

    private static func userData(_ dto: BaseItemDto) -> UserItemData {
        UserItemData(
            played: dto.userData?.isPlayed ?? false,
            playbackPositionTicks: Int64(dto.userData?.playbackPositionTicks ?? 0),
            playCount: dto.userData?.playCount ?? 0,
            isFavorite: dto.userData?.isFavorite ?? false,
            lastPlayedDate: dto.userData?.lastPlayedDate
        )
    }

    private static func perType(_ hashes: ImageBlurHashes?) -> [[String: String]] {
        guard let hashes else { return [] }
        return [
            hashes.art, hashes.backdrop, hashes.banner, hashes.box, hashes.boxRear, hashes.chapter, hashes.disc,
            hashes.logo, hashes.menu, hashes.primary, hashes.profile, hashes.screenshot, hashes.thumb,
        ].compactMap(\.self)
    }

    private static let kinds: [ImageKind] = [.primary, .logo, .thumb, .banner, .art, .disc, .chapter(index: 0)]
        + (-1...4).map { .backdrop(index: $0) }

    @Test("each kind maps exactly when the item is that kind and carries the ids and name that kind needs")
    func requiredFields() {
        for dto in Self.items(seed: 0x4E11) {
            let named = dto.id != nil && dto.name != nil
            #expect((dto.toMovie() != nil) == (dto.type == .movie && named))
            #expect((dto.toSeries() != nil) == (dto.type == .series && named))
            #expect((dto.toSeason() != nil) == (dto.type == .season && named && dto.seriesID != nil))
            #expect((dto.toEpisode() != nil) == (dto.type == .episode && named && dto.seriesID != nil && dto.seasonID != nil))
            #expect((dto.toMediaCollection() != nil) == named)
        }
    }

    /// The server ships one hash map per image type while a model keys artwork by tag, so the maps
    /// fold into one. A tag under two types keeps one of its hashes: both describe the same bytes.
    @Test("the blur hashes are every per-type hash keyed by its tag, and a model hands each image its own")
    func blurHashesFoldByTag() {
        for dto in Self.items(seed: 0xB10B) {
            let maps = Self.perType(dto.imageBlurHashes)
            let hashes = dto.tagBlurHashes
            #expect(Set(hashes.keys.map(\.rawValue)) == Set(maps.flatMap(\.keys)))
            for (tag, hash) in hashes {
                #expect(maps.contains { $0[tag.rawValue] == hash }, "\(tag) → \(hash)")
            }
            let refs: [ImageRef?] = Self.kinds.flatMap { kind in
                [dto.toMovie()?.imageRef(kind), dto.toSeries()?.imageRef(kind),
                 dto.toSeason()?.imageRef(kind), dto.toEpisode()?.imageRef(kind),
                 dto.toMediaCollection()?.imageRef(kind)]
            }
            for ref in refs.compactMap(\.self) {
                #expect(ref.blurHash == hashes[ref.tag])
            }
        }
    }

    @Test("a movie keeps what the server sent, its picture from the first video stream")
    func movie() throws {
        for dto in Self.items(seed: 0x30F1) where dto.type == .movie && dto.id != nil && dto.name != nil {
            let movie = try #require(dto.toMovie())
            let video = dto.mediaStreams?.first { $0.type == .video }
            #expect(Self.isTicks(movie.runtime, dto.runTimeTicks))
            #expect(movie == Movie(
                id: ItemID(rawValue: dto.id!), title: dto.name!, overview: dto.overview, year: dto.productionYear,
                runtime: movie.runtime, communityRating: dto.communityRating.map(Double.init),
                officialRating: dto.officialRating, genres: dto.genres ?? [],
                primaryTag: Self.tag(dto, "Primary"),
                backdropTags: (dto.backdropImageTags ?? []).map(ImageTag.init(rawValue:)),
                logoTag: Self.tag(dto, "Logo"), thumbTag: Self.tag(dto, "Thumb"),
                dateAdded: dto.dateCreated, userData: Self.userData(dto),
                width: video?.width, height: video?.height, videoRangeType: video?.videoRangeType?.rawValue,
                hasSubtitles: dto.hasSubtitles == true || (dto.mediaStreams ?? []).contains { $0.type == .subtitle },
                size: nil, blurHashes: dto.tagBlurHashes
            ))
        }
    }

    @Test("a series keeps what the server sent")
    func series() throws {
        for dto in Self.items(seed: 0x5E71) where dto.type == .series && dto.id != nil && dto.name != nil {
            #expect(try #require(dto.toSeries()) == Series(
                id: ItemID(rawValue: dto.id!), title: dto.name!, overview: dto.overview, year: dto.productionYear,
                status: dto.status, communityRating: dto.communityRating.map(Double.init),
                officialRating: dto.officialRating, genres: dto.genres ?? [],
                primaryTag: Self.tag(dto, "Primary"),
                backdropTags: (dto.backdropImageTags ?? []).map(ImageTag.init(rawValue:)),
                logoTag: Self.tag(dto, "Logo"), thumbTag: Self.tag(dto, "Thumb"), bannerTag: Self.tag(dto, "Banner"),
                dateAdded: dto.dateCreated, userData: Self.userData(dto), blurHashes: dto.tagBlurHashes
            ))
        }
    }

    @Test("a season keeps its series, number, artwork and episode count")
    func season() throws {
        for dto in Self.items(seed: 0x5EA5) where dto.type == .season && dto.id != nil && dto.name != nil && dto.seriesID != nil {
            #expect(try #require(dto.toSeason()) == Season(
                id: ItemID(rawValue: dto.id!), seriesID: ItemID(rawValue: dto.seriesID!), name: dto.name!,
                indexNumber: dto.indexNumber, primaryTag: Self.tag(dto, "Primary"), thumbTag: Self.tag(dto, "Thumb"),
                episodeCount: dto.childCount, blurHashes: dto.tagBlurHashes
            ))
        }
    }

    /// The parent artwork hints sit on list rows. A season's art is its primary, else its thumb, on
    /// the item the server names or else the season itself; a series' art is its primary, else its
    /// thumb. Neither carries a hash: the parent's hashes are not on this row.
    @Test("an episode keeps its parents, numbers and artwork, and points at its season's and series' art")
    func episode() throws {
        for dto in Self.items(seed: 0xE915)
        where dto.type == .episode && dto.id != nil && dto.name != nil && dto.seriesID != nil && dto.seasonID != nil {
            let episode = try #require(dto.toEpisode())
            let seasonRef = dto.parentPrimaryImageTag.map {
                ImageRef(itemID: ItemID(rawValue: dto.parentPrimaryImageItemID ?? dto.seasonID!), kind: .primary, tag: ImageTag(rawValue: $0))
            } ?? dto.parentThumbImageTag.map {
                ImageRef(itemID: ItemID(rawValue: dto.parentThumbItemID ?? dto.seasonID!), kind: .thumb, tag: ImageTag(rawValue: $0))
            }
            let seriesRef = dto.seriesPrimaryImageTag.map {
                ImageRef(itemID: ItemID(rawValue: dto.seriesID!), kind: .primary, tag: ImageTag(rawValue: $0))
            } ?? dto.seriesThumbImageTag.map {
                ImageRef(itemID: ItemID(rawValue: dto.seriesID!), kind: .thumb, tag: ImageTag(rawValue: $0))
            }
            #expect(Self.isTicks(episode.runtime, dto.runTimeTicks))
            #expect(episode == Episode(
                id: ItemID(rawValue: dto.id!), seriesID: ItemID(rawValue: dto.seriesID!),
                seasonID: ItemID(rawValue: dto.seasonID!), name: dto.name!, seriesName: dto.seriesName,
                indexNumber: dto.indexNumber, parentIndexNumber: dto.parentIndexNumber, overview: dto.overview,
                runtime: episode.runtime, primaryTag: Self.tag(dto, "Primary"),
                seasonImageRef: seasonRef, seriesImageRef: seriesRef,
                dateAdded: dto.dateCreated, userData: Self.userData(dto), blurHashes: dto.tagBlurHashes
            ))
        }
    }

    /// A library with no declared type is Jellyfin's mixed library, which is browsable.
    @Test("a library keeps its id, name and poster, and its type reads movies, shows, mixed when untyped, or other")
    func collection() throws {
        for dto in Self.items(seed: 0xC011) where dto.id != nil && dto.name != nil {
            let type: ParallaxCore.CollectionType = switch dto.collectionType {
            case .movies: .movies
            case .tvshows: .tvShows
            case nil: .mixed
            case let other?: .other(other.rawValue)
            }
            #expect(try #require(dto.toMediaCollection()) == MediaCollection(
                id: CollectionID(rawValue: dto.id!), name: dto.name!, collectionType: type,
                primaryTag: Self.tag(dto, "Primary"), blurHashes: dto.tagBlurHashes
            ))
        }
    }

    /// A chapter with no start cannot be seeked to, so it is dropped rather than put at zero. The
    /// ones kept keep their place in the server's list as their index.
    private static func chaptersMatch(_ chapters: [Chapter], _ dto: BaseItemDto) -> Bool {
        let kept = (dto.chapters ?? []).enumerated().filter { $0.element.startPositionTicks != nil }
        return chapters.count == kept.count && zip(chapters, kept).allSatisfy { chapter, source in
            chapter.index == source.offset && chapter.name == source.element.name
                && chapter.imageTag?.rawValue == source.element.imageTag
                && isTicks(chapter.start, source.element.startPositionTicks)
        }
    }

    @Test("a detail page opens for a movie, series, season or episode that maps, and carries its credits and chapters")
    func detail() {
        for dto in Self.items(seed: 0xDE7A) {
            let detail = dto.toItemDetail()
            let people = (dto.people ?? []).compactMap(\.name)
            let directorCredits = (dto.people ?? []).filter { $0.type == .director }.compactMap(\.name)
            let directors = directorCredits.enumerated()
                .filter { directorCredits.firstIndex(of: $0.element) == $0.offset }.map(\.element)
            let studios = (dto.studios ?? []).compactMap(\.name)
            let tagline = dto.taglines?.first
            switch detail {
            case nil:
                #expect([.movie, .series, .season, .episode].contains(dto.type) == false
                    || (dto.toMovie() == nil && dto.toSeries() == nil && dto.toSeason() == nil && dto.toEpisode() == nil))
            case .movie(let movie)?:
                #expect(dto.type == .movie && movie.movie == dto.toMovie())
                #expect(movie.tagline == tagline && movie.studios == studios && movie.people == people)
                #expect(movie.directors == directors)
                #expect(Self.chaptersMatch(movie.chapters, dto))
            case .series(let series)?:
                #expect(dto.type == .series && series.series == dto.toSeries())
                #expect(series.tagline == tagline && series.studios == studios && series.people == people)
            case .season(let season)?:
                #expect(dto.type == .season && season.season == dto.toSeason() && season.overview == dto.overview)
            case .episode(let episode)?:
                #expect(dto.type == .episode && episode.episode == dto.toEpisode() && episode.people == people)
                #expect(Self.chaptersMatch(episode.chapters, dto))
            }
        }
    }
}
