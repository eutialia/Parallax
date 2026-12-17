import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

@Suite("Which artwork a library item names, and what its copies keep")
struct LibraryModelProperties {
    private static let runs = 300

    /// Checks one model's refs against the tag each kind should read, for every kind and for
    /// backdrop indices at, inside and past both ends of the list.
    private static func expectRefs(
        _ ref: (ImageKind) -> ImageRef?, kinds: [ImageKind], itemID: ItemID,
        blurHashes: [ImageTag: String], tag expected: (ImageKind) -> ImageTag?,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for kind in kinds {
            let got = ref(kind)
            #expect(got?.tag == expected(kind), "\(kind)", sourceLocation: sourceLocation)
            guard let got else { continue }
            #expect(got.kind == kind && got.itemID == itemID, "\(kind)", sourceLocation: sourceLocation)
            #expect(got.blurHash == blurHashes[got.tag], "\(kind)", sourceLocation: sourceLocation)
        }
    }

    private static func backdrop(_ tags: [ImageTag], _ index: Int) -> ImageTag? {
        tags.indices.contains(index) ? tags[index] : nil
    }

    @Test("a movie names its primary, backdrops, logo and thumb, and nothing it has no tag for")
    func movieArtwork() {
        var random = SeededGenerator(seed: 0x4D0F)
        for _ in 0..<Self.runs {
            let movie = Gen.movie(&random)
            Self.expectRefs(movie.imageRef, kinds: Gen.imageKinds(backdrops: movie.backdropTags.count),
                            itemID: movie.id, blurHashes: movie.blurHashes) { kind in
                switch kind {
                case .primary: movie.primaryTag
                case .backdrop(let index): Self.backdrop(movie.backdropTags, index)
                case .logo: movie.logoTag
                case .thumb: movie.thumbTag
                case .banner, .art, .disc, .chapter: nil
                }
            }
        }
    }

    @Test("a series also names its banner")
    func seriesArtwork() {
        var random = SeededGenerator(seed: 0x5E21)
        for _ in 0..<Self.runs {
            let series = Gen.series(&random)
            Self.expectRefs(series.imageRef, kinds: Gen.imageKinds(backdrops: series.backdropTags.count),
                            itemID: series.id, blurHashes: series.blurHashes) { kind in
                switch kind {
                case .primary: series.primaryTag
                case .backdrop(let index): Self.backdrop(series.backdropTags, index)
                case .logo: series.logoTag
                case .thumb: series.thumbTag
                case .banner: series.bannerTag
                case .art, .disc, .chapter: nil
                }
            }
        }
    }

    @Test("a season names its primary and thumb; an episode and a library only their primary")
    func seasonEpisodeAndLibraryArtwork() {
        var random = SeededGenerator(seed: 0x5EA5)
        let kinds = Gen.imageKinds(backdrops: 1)
        for _ in 0..<Self.runs {
            let season = Gen.season(&random)
            Self.expectRefs(season.imageRef, kinds: kinds, itemID: season.id, blurHashes: season.blurHashes) { kind in
                switch kind {
                case .primary: season.primaryTag
                case .thumb: season.thumbTag
                default: nil
                }
            }
            let episode = Gen.episode(&random)
            Self.expectRefs(episode.imageRef, kinds: kinds, itemID: episode.id, blurHashes: episode.blurHashes) {
                $0 == .primary ? episode.primaryTag : nil
            }
            let library = Gen.collection(&random)
            Self.expectRefs(library.imageRef, kinds: kinds, itemID: ItemID(rawValue: library.id.rawValue),
                            blurHashes: library.blurHashes) { $0 == .primary ? library.primaryTag : nil }
        }
    }

    /// Landscape surfaces want the 16:9 still first; a parent poster center-crops, which still
    /// beats an empty placeholder.
    @Test("an episode's still-first artwork is its own still, then its season's, then its series'")
    func stillFirst() {
        var random = SeededGenerator(seed: 0x571F)
        for _ in 0..<Self.runs {
            let episode = Gen.episode(&random)
            #expect(episode.stillFirstImageRef == (episode.imageRef(.primary) ?? episode.seasonImageRef ?? episode.seriesImageRef))
            #expect((episode.stillFirstImageRef == nil)
                    == (episode.primaryTag == nil && episode.seasonImageRef == nil && episode.seriesImageRef == nil))
        }
    }

    /// A series is a folder: claiming a runtime would give every series tile a bogus progress bar.
    @Test("an item reads its model's own fields, and a series has no runtime and no progress")
    func itemReadsItsModel() {
        var random = SeededGenerator(seed: 0x17E3)
        for _ in 0..<Self.runs {
            let item = Gen.item(&random)
            let fields: (ItemID, String, String?, Duration?, UserItemData) = switch item {
            case .movie(let m): (m.id, m.title, m.overview, m.runtime, m.userData)
            case .series(let s): (s.id, s.title, s.overview, nil, s.userData)
            case .episode(let e): (e.id, e.name, e.overview, e.runtime, e.userData)
            }
            #expect(item.id == fields.0 && item.displayTitle == fields.1 && item.overview == fields.2)
            #expect(item.runtime == fields.3 && item.userData == fields.4)
            #expect(item.playbackProgress == fields.4.playedFraction(runtime: fields.3))
        }
    }

    /// The copies once re-initialised each model by hand, and a Favorite toggle stripped every
    /// BlurHash until a full reload.
    @Test("a copy with new user data or a favorite flag changes that and nothing else")
    func userDataCopies() {
        var random = SeededGenerator(seed: 0xC097)
        for _ in 0..<Self.runs {
            let item = Gen.item(&random)
            let data = Gen.userData(&random)
            let first = Bool.random(using: &random), second = Bool.random(using: &random)
            #expect(item.withUserData(data).userData == data)
            #expect(item.withUserData(data).withUserData(item.userData) == item)
            #expect(item.withFavorite(first).userData == item.userData.withFavorite(first))
            #expect(item.withFavorite(first).withFavorite(second) == item.withFavorite(second))
        }
    }

    @Test("parent artwork is set on an episode and leaves a movie or a series as it was")
    func parentArtworkCopies() {
        var random = SeededGenerator(seed: 0xA27E)
        for _ in 0..<Self.runs {
            let item = Gen.item(&random)
            let ref = Gen.maybe(Gen.imageRef(&random), &random)
            let season = item.withSeasonImageRef(ref), series = item.withSeriesImageRef(ref)
            guard case .episode(let episode) = item else {
                #expect(season == item && series == item)
                continue
            }
            guard case .episode(let withSeason) = season, case .episode(let withSeries) = series else {
                Issue.record("an episode came back as another kind")
                continue
            }
            #expect(withSeason.seasonImageRef == ref && withSeason.withSeasonImageRef(episode.seasonImageRef) == episode)
            #expect(withSeries.seriesImageRef == ref && withSeries.withSeriesImageRef(episode.seriesImageRef) == episode)
        }
    }
}
