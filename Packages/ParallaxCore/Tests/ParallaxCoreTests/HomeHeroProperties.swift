import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

@Suite("What the Home hero is keyed by, and what its play button says")
struct HomeHeroProperties {
    /// The hero presents a series but plays an episode, so its identity follows what is on screen:
    /// keying it off the play target would make two entries for one show.
    @Test("an entry is identified by what it presents, not what it plays")
    func identityFollowsThePresentation() {
        var random = SeededGenerator(seed: 0x4E70)
        for _ in 0..<300 {
            let entry = HomeHeroFeedEntry(presentation: Gen.item(&random), playTarget: Gen.item(&random),
                                          eyebrow: Gen.pick([.newlyAdded, .newEpisodeAvailable], &random))
            #expect(entry.id == entry.presentation.id)
            #expect(entry.playButtonTitle == HomeHeroFeedEntry.playButtonTitle(for: entry.playTarget))
        }
    }

    /// A resume names the episode it starts, because "Resume" alone is ambiguous on a series hero.
    /// A series' own position ticks don't make a folder resumable, and a played item starts over.
    @Test("the button says Resume, with the episode when both its numbers are known, only for a started, unwatched movie or episode")
    func playButtonTitle() throws {
        var random = SeededGenerator(seed: 0x9A7E)
        for _ in 0..<500 {
            let target = Gen.item(&random)
            let title = HomeHeroFeedEntry.playButtonTitle(for: target)
            let resumes = switch target {
            case .series: false
            case .movie, .episode: !target.userData.played && target.userData.playbackPositionTicks > 0
            }
            guard resumes else {
                #expect(title == "Play")
                continue
            }
            let expected = if case .episode(let episode) = target,
                              let season = episode.parentIndexNumber, let index = episode.indexNumber {
                "Resume S\(season) E\(index)"
            } else {
                "Resume"
            }
            #expect(title == expected)
        }
    }

    /// The eyebrow is drawn straight from its raw value.
    @Test("each eyebrow reads as its copy")
    func eyebrowCopy() {
        for eyebrow in [HeroEyebrow.newlyAdded, .newEpisodeAvailable] {
            let copy = switch eyebrow {
            case .newlyAdded: "NEWLY ADDED"
            case .newEpisodeAvailable: "NEW EPISODE AVAILABLE"
            }
            #expect(eyebrow.rawValue == copy)
        }
    }
}
