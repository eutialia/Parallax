import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

/// The line of facts under a detail page's title, and the badges beside it.
@Suite("What a detail page's metadata line and badges say")
struct DetailMetadataProperties {
    private static let runs = 500

    /// A server's blank certificate is as absent as a missing one, and a near-zero runtime means
    /// "not scanned yet", not a zero-minute film.
    private static func expectedParts(year: Int?, runtime: Duration?, middle: String?, rating: Double?, certificate: String?) -> [String] {
        let minutes = runtime.map { Int($0.components.seconds / 60) }.flatMap { $0 > 0 ? "\($0) min" : nil }
        return [year.map(String.init), minutes ?? middle, rating.map { String(format: "★ %.1f", $0) }, certificate]
            .compactMap(\.self).filter { !$0.isEmpty }
    }

    @Test("a movie's line reads year, whole minutes, one-decimal rating and certificate, dropping what is unknown or blank")
    func movieLine() throws {
        var random = SeededGenerator(seed: 0x3E7A)
        for _ in 0..<Self.runs {
            let movie = Gen.movie(&random)
            let metadata = DetailMetadata(movie: movie)
            #expect(metadata.textParts == Self.expectedParts(
                year: movie.year, runtime: movie.runtime, middle: nil,
                rating: movie.communityRating, certificate: movie.officialRating))
            #expect(metadata.textParts.allSatisfy { !$0.isEmpty })
            if let rating = movie.communityRating {
                let part = try #require(metadata.textParts.first { $0.hasPrefix("★ ") })
                let shown = try #require(Double(part.dropFirst(2)))
                #expect(abs(shown - rating) <= 0.05 + 1e-9 && part.split(separator: ".").last?.count == 1, "\(rating) → \(part)")
            }
            #expect(metadata.hasSubtitles == movie.hasSubtitles)
        }
    }

    /// 4K from either dimension, so a cropped scope film at 3840×1600 still reads 4K. HDR from any
    /// flavour Jellyfin reports, in any case.
    @Test("a movie's badges are 4K then HDR, each exactly when its stream says so")
    func movieBadges() {
        var random = SeededGenerator(seed: 0xB4D6)
        let hdr = ["HDR", "DOVI", "DOLBY", "HLG"]
        for _ in 0..<Self.runs {
            let movie = Gen.movie(&random)
            let range = movie.videoRangeType.map { Bool.random(using: &random) ? $0.lowercased() : $0 }
            let probe = Movie(id: movie.id, title: movie.title, overview: nil, year: nil, runtime: nil, communityRating: nil,
                              officialRating: nil, genres: [], primaryTag: nil, backdropTags: [], logoTag: nil, thumbTag: nil,
                              userData: movie.userData, width: movie.width, height: movie.height, videoRangeType: range)
            let is4K = (movie.width ?? 0) >= 3800 || (movie.height ?? 0) >= 2000
            let isHDR = range.map { value in hdr.contains { value.uppercased().contains($0) } } ?? false
            #expect(DetailMetadata(movie: probe).qualityLabels == (is4K ? ["4K"] : []) + (isHDR ? ["HDR"] : []),
                    "\(String(describing: movie.width))×\(String(describing: movie.height)) \(String(describing: range))")
        }
    }

    /// A series is a folder: quality and subtitles live on its episodes.
    @Test("a series' line reads year, status, rating and certificate, and claims no badge or subtitles")
    func seriesLine() {
        var random = SeededGenerator(seed: 0x5E1E)
        for _ in 0..<Self.runs {
            let series = Gen.series(&random)
            let metadata = DetailMetadata(series: series)
            #expect(metadata.textParts == Self.expectedParts(
                year: series.year, runtime: nil, middle: series.status,
                rating: series.communityRating, certificate: series.officialRating))
            #expect(metadata.qualityLabels.isEmpty)
            #expect(metadata.hasSubtitles == false)
        }
    }

    /// The hero skips the whole row when it is empty, so a lone subtitle mark still counts.
    @Test("a metadata line is empty only with no text, no badge and no subtitle mark")
    func emptiness() {
        let words: [[String]] = [[], ["2010"]], marks: [[String]] = [[], ["4K"]]
        for text in words {
            for badges in marks {
                for subtitles in [false, true] {
                    let metadata = DetailMetadata(textParts: text, qualityLabels: badges, hasSubtitles: subtitles)
                    #expect(metadata.isEmpty == (text.isEmpty && badges.isEmpty && subtitles == false), "\(text) \(badges) \(subtitles)")
                }
            }
        }
    }
}
