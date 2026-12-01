import CoreMedia
import Foundation
import ParallaxFeatures
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// What the scrub bar draws of a seek: the virtual playhead a gesture or a commit promises, the
/// concrete one where the picture is, and the span between them the pulse sweeps.
@MainActor
@Suite("The scrub bar during a seek", .timeLimit(.minutes(1)))
struct PlayerSeekSpanScenarios {
    private func fraction(_ seconds: Double) -> Double { HeatAtTenMinutes.fraction(seconds) }

    @Test("a seek spans from where the picture was to its target, in either direction, and its band covers the stretch between them in track order, until the engine observes a frame there",
          arguments: [3000.0, 120.0])
    func aSeekSpansItsJump(target: Double) async throws {
        let heat = try await HeatAtTenMinutes.open()
        #expect(heat.player.seekSpan == nil)

        await heat.player.commitSeek(to: .seconds(target))

        let delta = try #require(heat.player.seekSpan).delta
        #expect(delta == SeekDelta(from: fraction(600), to: fraction(target)))
        #expect(delta.isForward == (target > 600))
        #expect([delta.lower, delta.upper] == [fraction(600), fraction(target)].sorted())
        try await heat.plays(600, .stale)
        #expect(heat.player.seekSpan?.delta == delta)

        try await heat.plays(target)
        #expect(heat.player.seekSpan == nil)
        #expect(heat.player.flight == nil)
    }

    @Test("a gesture moves the virtual playhead while the concrete one stays on the picture, and a commit keeps it there until the engine lands")
    func theVirtualPlayheadRidesTheGesture() async throws {
        let heat = try await HeatAtTenMinutes.open()
        #expect(CMTimeGetSeconds(heat.player.virtualPosition) == 600)
        #expect(heat.player.concreteFraction == fraction(600))

        heat.player.beginPreview(at: .seconds(1200))
        #expect(CMTimeGetSeconds(heat.player.virtualPosition) == 1200)
        #expect(heat.player.concreteFraction == fraction(600))
        heat.player.beginPreview(at: .seconds(1800))
        #expect(CMTimeGetSeconds(heat.player.virtualPosition) == 1800)
        #expect(heat.player.flight?.stage == .previewing)
        #expect(heat.player.seekSpan == nil)

        await heat.player.commitSeek(to: .seconds(1800))
        #expect(CMTimeGetSeconds(heat.player.virtualPosition) == 1800)
        #expect(heat.player.concreteFraction == fraction(600))
    }

    @Test("a cancelled gesture puts both playheads back on the picture, with nothing left in flight")
    func aCancelledGestureLeavesNothing() async throws {
        let heat = try await HeatAtTenMinutes.open()
        heat.player.beginPreview(at: .seconds(5400))

        heat.player.cancelPreview()

        #expect(CMTimeGetSeconds(heat.player.virtualPosition) == 600)
        #expect(heat.player.concreteFraction == fraction(600))
        #expect(heat.player.flight == nil)
        #expect(heat.player.seekSpan == nil)
    }

    @Test("the chapter menu's highlight walks with the gesture and goes back with a cancel")
    func theCurrentChapterFollowsTheGesture() async throws {
        let heat = try await HeatAtTenMinutes.open(chapters: [("Opening", 0), (nil, 500), ("Heist", 1200)])
        try await heat.world.until { heat.player.chapters.count == 3 }
        try await heat.plays(700)
        #expect(heat.player.currentChapterID == 1)

        heat.player.beginPreview(at: .seconds(1300))
        #expect(heat.player.currentChapterID == 2)
        heat.player.beginPreview(at: .seconds(100))
        #expect(heat.player.currentChapterID == 0)
        heat.player.cancelPreview()
        #expect(heat.player.currentChapterID == 1)
    }

    @Test("seeks made before the first lands all span from where the picture still is, each a new flight")
    func unlandedSeeksChainToThePicture() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        let first = try #require(heat.player.seekSpan)
        try await heat.plays(600, .stale)

        await heat.player.commitSeek(to: .seconds(5400))
        let second = try #require(heat.player.seekSpan)
        #expect(second.delta == SeekDelta(from: fraction(600), to: fraction(5400)))
        #expect(second.id > first.id)
        #expect(CMTimeGetSeconds(try #require(heat.player.flight).played) == 600)

        await heat.player.commitSeek(to: .seconds(120))
        let third = try #require(heat.player.seekSpan)
        #expect(third.delta == SeekDelta(from: fraction(600), to: fraction(120)))
        #expect(!third.delta.isForward)
        #expect(heat.player.concreteFraction == fraction(600))
    }

    @Test("once a seek lands, the next one spans from where it landed")
    func aLandedSeekStartsAFreshSpan() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        try await heat.plays(3000)

        await heat.player.commitSeek(to: .seconds(1800))

        #expect(heat.player.seekSpan?.delta == SeekDelta(from: fraction(3000), to: fraction(1800)))
    }

    @Test("a film of unknown length seeks with no span to draw")
    func anUnknownRuntimeHasNoSpan() async throws {
        let heat = try await HeatAtTenMinutes.open()
        try await heat.beat(.playing(600, duration: .indefinite))
        try #require(!heat.player.hasKnownDuration)

        await heat.player.commitSeek(to: .seconds(3000))

        #expect(heat.player.flight != nil)
        #expect(heat.player.seekSpan == nil)
    }

    @Test("a gesture over an unlanded seek, and the seek it commits, span from where the picture still is")
    func aGestureOverAnUnlandedSeekChainsToThePicture() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        try await heat.plays(600, .stale)

        heat.player.beginPreview(at: .seconds(5400))
        #expect(heat.player.flight?.stage == .previewing)
        #expect(heat.player.seekSpan == nil)
        #expect(heat.player.concreteFraction == fraction(600))
        heat.player.beginPreview(at: .seconds(4200))
        #expect(heat.player.flight.map { CMTimeGetSeconds($0.requested) } == 4200)

        await heat.player.commitSeek(to: .seconds(4200))

        #expect(heat.player.flight?.stage == .committed)
        #expect(heat.player.seekSpan?.delta == SeekDelta(from: fraction(600), to: fraction(4200)))
    }

    @Test("a gesture cancelled over an unlanded seek hands that seek back, under the gesture's flight")
    func aCancelledGestureRestoresTheSeekItInterrupted() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        heat.player.beginPreview(at: .seconds(5400))
        let gesture = try #require(heat.player.flight).id

        heat.player.cancelPreview()

        let span = try #require(heat.player.seekSpan)
        #expect(span.id == gesture)
        #expect(span.delta == SeekDelta(from: fraction(600), to: fraction(3000)))
    }

    @Test("a runtime the engine restates mid-seek moves the span's fractions and keeps its flight")
    func aRestatedRuntimeKeepsTheFlight() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        let before = try #require(heat.player.seekSpan)

        try await heat.beat(.playing(600, duration: .seconds(10404), provenance: .stale))

        let after = try #require(heat.player.seekSpan)
        #expect(after.id == before.id)
        #expect(after.delta == SeekDelta(from: 600 / 10404, to: 3000 / 10404))
        #expect(CMTimeGetSeconds(heat.player.currentDuration) == 10404)
    }

    @Test("once the engine projects from the target, the concrete playhead follows it while the span still shows the jump, and the next seek spans from there")
    func aProjectedBeatLandsTheFlight() async throws {
        let heat = try await HeatAtTenMinutes.open()
        await heat.player.commitSeek(to: .seconds(3000))
        try await heat.plays(600, .stale)
        #expect(heat.player.flight?.stage == .committed)
        #expect(heat.player.concreteFraction == fraction(600))

        try await heat.plays(3002, .projected)

        #expect(heat.player.flight?.stage == .landing)
        #expect(heat.player.concreteFraction == fraction(3002))
        #expect(heat.player.seekSpan?.delta.from == fraction(600))
        await heat.player.commitSeek(to: .seconds(4200))
        #expect(heat.player.seekSpan?.delta.from == fraction(3002))
    }
}
