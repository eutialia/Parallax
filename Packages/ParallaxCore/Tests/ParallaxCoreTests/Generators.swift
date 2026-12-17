import Foundation
import ParallaxCore
import ParallaxCoreTestSupport

/// Library values for the properties, each field drawn from what servers really send plus the
/// values that sit on a rule's edge: a missing field, an empty string, zero, a runtime under a
/// minute, a position at or past the runtime, a backdrop index just outside the list.
enum Gen {
    static func maybe<T>(_ value: T, _ random: inout SeededGenerator, nilOneIn odds: Int = 3) -> T? {
        Int.random(in: 0..<odds, using: &random) == 0 ? nil : value
    }

    static func pick<T>(_ values: [T], _ random: inout SeededGenerator) -> T {
        values.randomElement(using: &random)!
    }

    static func tag(_ random: inout SeededGenerator) -> ImageTag {
        ImageTag(rawValue: "t\(UInt32.random(in: 0...UInt32.max, using: &random))")
    }

    /// Hashes for some of `tags`, and one for a tag the item doesn't carry.
    static func blurHashes(for tags: [ImageTag], _ random: inout SeededGenerator) -> [ImageTag: String] {
        var hashes: [ImageTag: String] = [:]
        for tag in tags where Bool.random(using: &random) { hashes[tag] = "L\(tag.rawValue)" }
        hashes[Self.tag(&random)] = "Lstray"
        return hashes
    }

    /// Every kind, with backdrop indices at and around the ends of a list of `backdrops`.
    static func imageKinds(backdrops: Int) -> [ImageKind] {
        [.primary, .logo, .thumb, .banner, .art, .disc, .chapter(index: 0)]
            + Set([-1, 0, 1, backdrops - 1, backdrops, backdrops + 1, 99]).sorted().map { .backdrop(index: $0) }
    }

    /// Runtimes: none, zero, under a minute, exact minutes, minutes and seconds, fractional seconds
    /// as an SMB file's duration reads, and a long film.
    static func runtime(_ random: inout SeededGenerator) -> Duration? {
        switch Int.random(in: 0..<8, using: &random) {
        case 0: nil
        case 1: .zero
        case 2: .seconds(Int.random(in: 1...59, using: &random))
        case 3: .seconds(60 * Int.random(in: 1...200, using: &random))
        case 4: .seconds(Int.random(in: 60...14_400, using: &random))
        case 5: .milliseconds(Int.random(in: 1_000...14_400_000, using: &random))
        case 6: .seconds(Double(Int.random(in: 60...10_800, using: &random)) + 0.96)
        default: .seconds(Int.random(in: 14_400...36_000, using: &random))
        }
    }

    static func ticks(_ duration: Duration) -> Int64 {
        Int64(duration / .nanoseconds(100))
    }

    /// A position against `runtime`: unstarted, a tick in, mid-way, at the end, past it.
    static func position(against runtime: Duration?, _ random: inout SeededGenerator) -> Int64 {
        let total = runtime.map(ticks) ?? LibraryFixtures.ticks(minutes: 45)
        switch Int.random(in: 0..<6, using: &random) {
        case 0: return 0
        case 1: return 1
        case 2: return total
        case 3: return total + Int64.random(in: 1...LibraryFixtures.ticks(minutes: 10), using: &random)
        default: return total > 1 ? Int64.random(in: 1..<total, using: &random) : 1
        }
    }

    static func userData(position: Int64, _ random: inout SeededGenerator) -> UserItemData {
        UserItemData(
            played: Int.random(in: 0..<4, using: &random) == 0,
            playbackPositionTicks: position,
            playCount: Int.random(in: 0...5, using: &random),
            isFavorite: Bool.random(using: &random),
            lastPlayedDate: maybe(Date(timeIntervalSince1970: Double(Int.random(in: 0...2_000_000_000_000, using: &random)) / 1000), &random)
        )
    }

    static func userData(_ random: inout SeededGenerator) -> UserItemData {
        userData(position: position(against: runtime(&random), &random), &random)
    }

    static let names = ["Pilot", "The One With the Embryos", "", "Ozymandias", "千と千尋", " "]

    static func movie(_ random: inout SeededGenerator) -> Movie {
        let primary = maybe(tag(&random), &random)
        let backdrops = (0..<Int.random(in: 0...3, using: &random)).map { _ in tag(&random) }
        let logo = maybe(tag(&random), &random)
        let thumb = maybe(tag(&random), &random)
        let runtime = runtime(&random)
        return Movie(
            id: ItemID(rawValue: "m\(Int.random(in: 0...999, using: &random))"),
            title: pick(["Heat", "Inception", ""], &random), overview: maybe("o", &random),
            year: maybe(Int.random(in: 1900...2030, using: &random), &random), runtime: runtime,
            communityRating: maybe(Double(Int.random(in: 0...1000, using: &random)) / 100, &random),
            officialRating: maybe(pick(["PG-13", "R", "TV-MA", ""], &random), &random),
            genres: [], primaryTag: primary, backdropTags: backdrops, logoTag: logo, thumbTag: thumb,
            userData: userData(position: position(against: runtime, &random), &random),
            width: maybe(pick([1280, 1920, 3799, 3800, 3840, 4096], &random), &random),
            height: maybe(pick([720, 1080, 1600, 1999, 2000, 2160], &random), &random),
            videoRangeType: maybe(pick(videoRanges, &random), &random),
            hasSubtitles: Bool.random(using: &random), size: maybe(Int64.random(in: 1...1 << 40, using: &random), &random),
            blurHashes: blurHashes(for: [primary, logo, thumb].compactMap(\.self) + backdrops, &random)
        )
    }

    static let videoRanges = ["SDR", "HDR10", "hdr10", "HDR10Plus", "HLG", "DOVI", "DOVIWithHDR10", "DOVIInvalid", "DolbyVision", "Unknown", ""]

    static func series(_ random: inout SeededGenerator) -> Series {
        let primary = maybe(tag(&random), &random)
        let backdrops = (0..<Int.random(in: 0...3, using: &random)).map { _ in tag(&random) }
        let logo = maybe(tag(&random), &random)
        let thumb = maybe(tag(&random), &random)
        let banner = maybe(tag(&random), &random)
        return Series(
            id: ItemID(rawValue: "s\(Int.random(in: 0...999, using: &random))"),
            title: pick(["Breaking Bad", ""], &random), overview: maybe("o", &random),
            year: maybe(Int.random(in: 1900...2030, using: &random), &random),
            status: maybe(pick(["Ended", "Continuing", ""], &random), &random),
            communityRating: maybe(Double(Int.random(in: 0...1000, using: &random)) / 100, &random),
            officialRating: maybe(pick(["TV-14", "TV-MA", ""], &random), &random),
            genres: [], primaryTag: primary, backdropTags: backdrops, logoTag: logo, thumbTag: thumb,
            bannerTag: banner, userData: userData(&random),
            blurHashes: blurHashes(for: [primary, logo, thumb, banner].compactMap(\.self) + backdrops, &random)
        )
    }

    static func season(_ random: inout SeededGenerator) -> Season {
        let primary = maybe(tag(&random), &random)
        let thumb = maybe(tag(&random), &random)
        return Season(
            id: ItemID(rawValue: "se\(Int.random(in: 0...999, using: &random))"), seriesID: ItemID(rawValue: "s"),
            name: "Season", indexNumber: maybe(Int.random(in: 0...9, using: &random), &random),
            primaryTag: primary, thumbTag: thumb, episodeCount: maybe(Int.random(in: 0...30, using: &random), &random),
            blurHashes: blurHashes(for: [primary, thumb].compactMap(\.self), &random)
        )
    }

    static func imageRef(_ random: inout SeededGenerator) -> ImageRef {
        ImageRef(itemID: ItemID(rawValue: "p\(Int.random(in: 0...99, using: &random))"),
                 kind: pick(imageKinds(backdrops: 2), &random), tag: tag(&random), blurHash: maybe("Lparent", &random))
    }

    /// Season and episode numbers: unknown, the specials season 0, ordinary, and large.
    static func index(_ random: inout SeededGenerator) -> Int? {
        maybe(pick([0, 1, 2, 9, 10, 99, 1000], &random), &random)
    }

    static func episode(_ random: inout SeededGenerator) -> Episode {
        let primary = maybe(tag(&random), &random)
        let runtime = runtime(&random)
        return Episode(
            id: ItemID(rawValue: "e\(Int.random(in: 0...9999, using: &random))"), seriesID: ItemID(rawValue: "s"),
            seasonID: ItemID(rawValue: "se"), name: pick(names, &random),
            seriesName: maybe(pick(["Breaking Bad", "", "Friends"], &random), &random),
            indexNumber: index(&random), parentIndexNumber: index(&random), overview: maybe("o", &random),
            runtime: runtime, primaryTag: primary,
            seasonImageRef: maybe(imageRef(&random), &random), seriesImageRef: maybe(imageRef(&random), &random),
            userData: userData(position: position(against: runtime, &random), &random),
            blurHashes: blurHashes(for: [primary].compactMap(\.self), &random)
        )
    }

    static func collection(_ random: inout SeededGenerator) -> MediaCollection {
        let primary = maybe(tag(&random), &random)
        return MediaCollection(
            id: CollectionID(rawValue: "c\(Int.random(in: 0...999, using: &random))"), name: "Movies",
            collectionType: pick([.movies, .tvShows, .mixed, .other("music")], &random), primaryTag: primary,
            blurHashes: blurHashes(for: [primary].compactMap(\.self), &random)
        )
    }

    static func item(_ random: inout SeededGenerator) -> Item {
        switch Int.random(in: 0..<3, using: &random) {
        case 0: .movie(movie(&random))
        case 1: .series(series(&random))
        default: .episode(episode(&random))
        }
    }
}
