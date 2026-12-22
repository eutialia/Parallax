import CoreGraphics
import Foundation
import ParallaxCoreTestSupport
import ParallaxSubtitles
import Testing

/// The driver as the overlay runs it: a real display showing a real file, the player's clock
/// moved by the test.
@MainActor
@Suite("SubtitleDriver", .timeLimit(.minutes(1)))
struct SubtitleDriverTests {
    /// What the overlay and the player feed the driver each tick.
    private final class Inputs {
        var seconds: Double? = 2
        var rect = CGRect(x: 0, y: 0, width: 390, height: 220)
        var pushes = 0
    }

    private let clock = TestClock()
    /// The overlay's tick, about fifteen a second.
    private let tick = Duration.milliseconds(66)
    private let inputs = Inputs()
    private let driver = SubtitleDriver()
    private let display: SubtitleDisplay
    private let events: DisplayEvents

    private static let lines = SubtitleDocument(url: URL(string: "smb://share/film.srt")!, languageCode: nil)
    private static let authored = SubtitleDocument(url: URL(string: "smb://share/film.ass")!, languageCode: nil)

    init() throws {
        let srt = try SubtitleFixtureFile.twoLinesSRT.data
        let ass = try SubtitleFixtureFile.yellowTopLeftASS.data
        display = SubtitleDisplay { url in .data(url.pathExtension == "srt" ? srt : ass) }
        events = DisplayEvents(of: display)
    }

    private func show(_ document: SubtitleDocument) async {
        let landed = events.all.count
        display.show(document)
        await events.reach(landed + 1)
    }

    private func run() async throws -> Task<Void, Never> {
        let feed = SubtitleFeed(
            source: { [display] in display.renderer.map { ($0, display.rendererGeneration) } },
            engineSeconds: { [inputs] in inputs.seconds },
            clock: clock
        )
        let task = Task { [driver, inputs] in
            await driver.run(feed, scale: 3) {
                SubtitleDriver.Canvas(rect: inputs.rect, storage: nil)
            } onCanvasPushed: {
                inputs.pushes += 1
            }
        }
        try await clock.waitForSleep(dueIn: tick)
        return task
    }

    private func nextTick() async throws {
        clock.advance(by: tick)
        try await clock.waitForSleep(dueIn: tick)
    }

    @Test("a new subtitle, or a new overlay size, gets its canvas before its first frame, and an unchanged one is not pushed again")
    func canvasFollowsTheSubtitleAndTheOverlay() async throws {
        await show(Self.lines)
        let running = try await run()
        #expect(inputs.pushes == 1)
        // The canvas is in pixels: the overlay is 390 x 220 points at 3x.
        #expect(driver.shownFrame?.canvasSize == CGSize(width: 1170, height: 660))

        try await nextTick()
        #expect(inputs.pushes == 1)

        inputs.rect.size.height = 300
        try await nextTick()
        #expect(inputs.pushes == 2)
        #expect(driver.shownFrame?.canvasSize == CGSize(width: 1170, height: 900))

        await show(Self.authored)
        try await nextTick()
        #expect(inputs.pushes == 3)
        // The authored file's line is in the top-left corner, the plain one's at the bottom.
        #expect((driver.shownFrame?.imageRect.maxY ?? 900) < 450)
        running.cancel()
        await running.value
    }

    @Test("while the engine clock can't be read the line is hidden, and it returns with the clock")
    func unreadableClockHidesTheLine() async throws {
        await show(Self.lines)
        let running = try await run()
        #expect(driver.shownFrame?.image != nil)

        inputs.seconds = nil
        try await nextTick()
        #expect(driver.shownFrame == nil)

        inputs.seconds = 2
        try await nextTick()
        #expect(driver.shownFrame?.image != nil)
        running.cancel()
        await running.value
    }

    @Test("turning the subtitle off clears the drawn line, and the next subtitle draws on a canvas of its own")
    func offClearsTheLine() async throws {
        await show(Self.lines)
        let running = try await run()
        #expect(driver.shownFrame?.image != nil)

        display.clear()
        try await nextTick()
        #expect(driver.shownFrame == nil)

        await show(Self.authored)
        try await nextTick()
        #expect(inputs.pushes == 2)
        #expect(driver.shownFrame?.image != nil)
        running.cancel()
        await running.value
    }

    @Test("advancing the playhead transitions between cues without any canvas or renderer change")
    func playheadAdvanceChangesTheDrawnCue() async throws {
        await show(Self.lines)
        let running = try await run()
        let first = try #require(driver.shownFrame?.image)

        // Advance into the empty gap between cue 1 (1–3s) and cue 2 (5–7s).
        inputs.seconds = 4
        try await nextTick()
        #expect(driver.shownFrame?.image == nil)

        // Advance onto cue 2 (5–7s): a fresh bitmap must appear.
        inputs.seconds = 6
        try await nextTick()
        let second = try #require(driver.shownFrame?.image)
        #expect(second !== first)

        running.cancel()
        await running.value
    }

    @Test("changing subtitle appearance or appending streamed lines while paused redraws at the same timestamp")
    func styleChangeAndStreamedLinesWhilePausedRedraw() async throws {
        await show(Self.lines)
        let running = try await run()
        let initialRect = try #require(driver.shownFrame?.imageRect)

        // Applying a style override (larger font scale) while paused redraws on a subsequent tick.
        display.applyAppearance(converted: SubtitleStyleOverride(fontScale: 2.0))
        for _ in 0..<20 {
            try await nextTick()
            if let updated = driver.shownFrame?.imageRect, updated.height > initialRect.height {
                break
            }
            await Task.yield()
        }
        let scaledRect = try #require(driver.shownFrame?.imageRect)
        #expect(scaledRect.height > initialRect.height)

        // Reloading the SAME renderer in place (the streamed-lines path, which keeps rendererGeneration
        // unchanged) while paused at the exact same timestamp also redraws.
        let renderer = try #require(display.renderer)
        let replacementSRT = Data("1\n00:00:01,000 --> 00:00:04,000\nLine one\nLine two\nLine three\n".utf8)
        try await renderer.load(replacementSRT, format: .srt)
        try await nextTick()
        let threeLineRect = try #require(driver.shownFrame?.imageRect)
        #expect(threeLineRect.height > scaledRect.height)

        running.cancel()
        await running.value
    }

    @Test("cancelling the drive loop and calling clear() mid-render never leaves a stale subtitle on screen")
    func cancelAndClearMidRenderNeverLeavesStaleCue() async throws {
        for iteration in 0..<25 {
            inputs.seconds = 2
            await show(Self.lines)
            let running = try await run()
            #expect(driver.shownFrame?.image != nil)

            // Trigger a fresh frame render (cue 2 at t=6s) and immediately mirror SubtitleOverlayView
            // turning subtitles off: clear display, cancel old loop, call driver.clear() concurrently
            // while `source.frame(at:)` is in flight.
            inputs.seconds = 6
            clock.advance(by: tick)
            await Task.yield()
            display.clear()
            running.cancel()
            driver.clear()
            await running.value
            #expect(driver.shownFrame == nil, "Stale cue survived clear on iteration \(iteration)")
        }
    }
}
