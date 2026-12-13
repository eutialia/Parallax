import Foundation
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
@testable import ParallaxPlayback

/// The chapter list a file's stored chapters become, over lists shaped like real ones and like
/// broken ones: out of order, starting together, and starting before the player's clock does.
@Suite("Stored chapters")
struct StoredChapterProperties {
    private static let second: Int64 = 1_000_000_000

    private static func stored(_ random: inout SeededGenerator) -> (chapters: [StoredChapter], zero: Int64) {
        let zero = [0, 0, 600 * second, Int64.random(in: -5 * second...900 * second, using: &random)].randomElement(using: &random)!
        let starts = [zero - second, zero, zero + 1, zero + second, 0, 1800 * second]
        let chapters = (0..<Int.random(in: 0...12, using: &random)).map { _ in
            StoredChapter(
                start: Bool.random(using: &random)
                    ? starts.randomElement(using: &random)! : .random(in: -10 * second...3600 * second, using: &random),
                name: [nil, "", "Opening", "Heist"].randomElement(using: &random)!)
        }
        return (chapters, zero)
    }

    @Test("the list is in time order with no two chapters starting together, none before zero, numbered from zero, and no name is empty")
    func listIsOrderedAndNumbered() {
        var random = SeededGenerator(seed: 114)
        for run in 0..<2000 {
            let (stored, zero) = Self.stored(&random)
            let chapters = stored.chapters(from: zero)

            #expect(chapters.map(\.index) == Array(chapters.indices), "run \(run)")
            #expect(zip(chapters, chapters.dropFirst()).allSatisfy { $0.start < $1.start }, "run \(run): \(chapters)")
            #expect(chapters.allSatisfy { $0.start >= .zero && $0.name != "" }, "run \(run): \(chapters)")
        }
    }

    @Test("every chapter stored after zero keeps its distance from it, and the chapters stored at or before zero leave only the last of them, at zero")
    func chaptersKeepTheirDistanceFromZero() {
        var random = SeededGenerator(seed: 115)
        for run in 0..<2000 {
            let (stored, zero) = Self.stored(&random)
            let chapters = stored.chapters(from: zero)

            let later = Set(stored.map(\.start).filter { $0 > zero }).sorted().map { Duration.nanoseconds($0 - zero) }
            let playingAtZero = stored.contains { $0.start <= zero }
            #expect(chapters.map(\.start) == (playingAtZero ? [.zero] : []) + later, "run \(run): \(stored) from \(zero)")
            if playingAtZero, let latest = stored.map(\.start).filter({ $0 <= zero }).max() {
                let name = stored.first { $0.start == latest }?.name
                #expect(chapters.first?.name == (name == "" ? nil : name), "run \(run): \(stored) from \(zero)")
            }
        }
    }
}
