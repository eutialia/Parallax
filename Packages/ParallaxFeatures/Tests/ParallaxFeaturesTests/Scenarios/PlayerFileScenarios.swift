import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// An SMB film's open through the share.
@MainActor
@Suite("Player file films", .timeLimit(.minutes(1)))
struct PlayerFileScenarios {
    private static let length = Duration.seconds(6000)

    private func launch() async throws -> AppWorld {
        try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
    }

    @Test("a film the share cannot open shows the error without opening a stream, and Try Again plays it once the share opens it")
    func unopenableFilmRetries() async throws {
        let world = try await launch()
        world.nas.setFileSizeOutcome(.fails(FileShareError.notFound))
        try await world.playSMBFilm()

        let player = try await world.openPlayerToItsError()
        #expect(world.engines.count == 0)
        world.nas.setFileSizeOutcome(.fromContents)
        await player.retry()

        try await world.until { world.engines.count == 1 && world.engine.calls.contains("play") }
        try await world.streamPlays(at: .seconds(1), of: Self.length)
        #expect(player.phase == .playing)
    }

    @Test("Try Again pressed twice opens the film once")
    func doubleRetryOpensOnce() async throws {
        let world = try await launch()
        world.nas.setFileSizeOutcome(.fails(FileShareError.notFound))
        try await world.playSMBFilm()

        let player = try await world.openPlayerToItsError()
        world.nas.setFileSizeOutcome(.fromContents)
        async let first: Void = player.retry()
        async let second: Void = player.retry()
        _ = await (first, second)

        #expect(world.engines.count == 1)
    }
}
