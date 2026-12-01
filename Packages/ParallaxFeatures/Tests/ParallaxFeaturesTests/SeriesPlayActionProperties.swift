import ParallaxCore
import ParallaxCoreTestSupport
import Testing
@testable import ParallaxFeatures

@Suite("The series play pill")
struct SeriesPlayActionProperties {

    private static let cases = 2_000

    private static func number(_ random: inout SeededGenerator) -> Int? {
        switch Int.random(in: 0..<6, using: &random) {
        case 0: nil
        case 1: 1
        case 2: Int.random(in: 100...1_200, using: &random)
        case 3: Int.random(in: 1990...2030, using: &random)
        default: Int.random(in: 0...99, using: &random)
        }
    }

    private static func episode(_ id: String, _ random: inout SeededGenerator) -> Episode? {
        guard Bool.random(using: &random) else { return nil }
        return makeEpisode(
            id,
            season: number(&random),
            index: number(&random),
            positionTicks: Bool.random(using: &random) ? 0 : Int64.random(in: 1...1_000_000, using: &random)
        )
    }

    @Test("the pill always has copy, aims at the next-up episode before the first, and says why it is inert")
    func availability() {
        var random = SeededGenerator(seed: 0x70_696C)
        for _ in 0..<Self.cases {
            let resume = Self.episode("next-up", &random), first = Self.episode("first", &random)
            let settled = Bool.random(using: &random)
            let action = SeriesPlayAction.resolve(resume: resume, first: first, episodesSettled: settled)

            #expect(action.title == "Play" || action.title == "Resume" || action.title.wholeMatch(of: /Resume S\d+ E\d+/) != nil)
            #expect(action.target == (resume ?? first)?.id)
            switch (action.target, settled) {
            case (let target?, _):
                #expect(action.availability == .ready(target))
                #expect(action.accessibilityHint.isEmpty)
            case (nil, false):
                #expect(action.availability == .loading)
                #expect(action.accessibilityHint == "Loading episodes")
            case (nil, true):
                #expect(action.availability == .unavailable)
                #expect(action.accessibilityHint == "No episodes available")
            }
            #expect(ItemPlayButtonLabel.title(for: .series(makeSeries("series")), resumeEpisode: resume)
                == SeriesPlayAction.resolve(resume: resume, first: nil, episodesSettled: true).title)
        }
    }

    @Test("Resume names the next-up episode when it is under way or past the first, and Play otherwise")
    func resumeOrPlay() {
        var random = SeededGenerator(seed: 0x72_6573)
        for _ in 0..<Self.cases {
            let resume = Self.episode("next-up", &random)
            let title = SeriesPlayAction.resolve(resume: resume, first: nil, episodesSettled: true).title
            guard let resume else {
                #expect(title == "Play")
                continue
            }
            let isFirst = (resume.parentIndexNumber ?? 1) == 1 && (resume.indexNumber ?? 1) == 1
            let resumes = resume.userData.isInProgress || !isFirst
            let numbered = resume.parentIndexNumber.flatMap { season in resume.indexNumber.map { "Resume S\(season) E\($0)" } }
            #expect(title == (resumes ? numbered ?? "Resume" : "Play"))
        }
    }

    @Test("the pill's reserve holds every season and episode number it was given, and reads Resume S99 E99 below a hundred")
    func reserveHoldsItsNumbers() {
        var random = SeededGenerator(seed: 0x72_7376)
        for _ in 0..<Self.cases {
            let seasons = (0..<Int.random(in: 0...4, using: &random)).compactMap { _ in Self.number(&random) }
            let episodes = (0..<Int.random(in: 0...4, using: &random)).compactMap { _ in Self.number(&random) }
            let reserve = ItemPlayButtonLabel.episodeReserveTitle(seasons: seasons, episodes: episodes)
            let match = reserve.wholeMatch(of: /Resume S(9+) E(9+)/)

            #expect(match != nil)
            #expect(match?.1.count == max(2, seasons.map { String($0).count }.max() ?? 0))
            #expect(match?.2.count == max(2, episodes.map { String($0).count }.max() ?? 0))
            if (seasons + episodes).allSatisfy({ (0...99).contains($0) }) {
                #expect(reserve == ItemPlayButtonLabel.layoutReserveTitle(for: .episodeNumbered))
            }
        }
        #expect(ItemPlayButtonLabel.layoutReserveTitle(for: .episodeNumbered) == "Resume S99 E99")
        #expect(ItemPlayButtonLabel.layoutReserveTitle(for: .verbOnly) == "Resume")
    }
}
