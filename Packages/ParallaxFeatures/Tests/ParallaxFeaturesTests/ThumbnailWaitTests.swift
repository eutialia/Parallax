// No end reaches: three races no fixture can win from outside the app: the player closing after a tile's thumbnail has parked under it, a folder left after its lookahead has queued at the gate for a permit, and a folder shown again before its last appearance has wound down. Parking, queueing and the hand-over send nothing to the share, the Keychain or the screen until they move on, so these cases read the provider's and the level's own state to know they won the race. The artwork scenarios prove what reaches the share.
import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
@testable import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import Testing

@MainActor
@Suite("Thumbnail waits", .timeLimit(.minutes(1)))
struct ThumbnailWaitTests {
    @Test("thumbnail generation waits while the player is on screen and finishes once it closes")
    func generationPausesUnderThePlayer() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([
            FileEntry(name: "Heat.mp4", isDirectory: false, size: 4096, modifiedAt: nil),
            FileEntry(name: "Ran.mp4", isDirectory: false, size: 4096, modifiedAt: nil),
        ], share: "Media")
        world.nas.setContents(AppWorld.mp4Bytes)
        world.nas.setContents(try AppWorld.film(), atPath: "Heat.mp4")
        let provider = world.app.services.mediaArtworkProvider
        let root = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { root.media.count == 2 }
        let (heat, ran) = (root.media[0], root.media[1])

        root.play(ran)
        try await world.until { await provider.isPausedForPlayback }
        let tile = Task { await provider.artwork(for: heat, ref: AppWorld.smbRef, sidecar: nil) }
        try await world.until { await provider.generationsPausedForPlayback == 1 }
        #expect(!world.requestedFiles.contains("Heat.mp4"))

        world.app.playback.dismiss()
        try await world.clock.waitForSleep(dueIn: .milliseconds(600))
        world.clock.advance(by: .milliseconds(600))
        let artwork = await tile.value

        #expect(artwork.duration == AppWorld.filmLength)
        #expect(SMBArtworkScenarios.frame(of: artwork) == "picture")
        #expect(await provider.isPausedForPlayback == false)
    }

    @Test("leaving a folder withdraws its queued thumbnails; only the folder on screen is fetched")
    func leavingAFolderWithdrawsItsThumbnails() async throws {
        let (world, hold) = try await AppWorld.launchSMBOverWAN()
        let provider = world.app.services.mediaArtworkProvider
        let (root, rootScreen) = world.showSMBLevel("")
        try await world.until { root.media.map(\.displayTitle) == ["Alpha", "Omega"] }
        let alpha = Task { await provider.artwork(for: root.media[0], ref: AppWorld.smbRef, sidecar: nil) }
        await hold.awaitArrivals(1)

        world.leave(root, rootScreen)
        alpha.cancel()
        let (films, filmsScreen) = world.showSMBLevel("Films")
        try await world.until { films.media.count == 8 }
        let firstFilm = Task { await provider.artwork(for: films.media[0], ref: AppWorld.smbRef, sidecar: nil) }
        films.prefetchWindow(from: 0, lookahead: 7)
        await hold.awaitArrivals(2)
        try await world.until { () async in await provider.queuedGenerations() == (visible: 0, prefetch: 7) }

        world.leave(films, filmsScreen)
        firstFilm.cancel()
        await filmsScreen.value
        let (_, rootAgain) = world.showSMBLevel(root)
        let alphaAgain = Task { await provider.artwork(for: root.media[0], ref: AppWorld.smbRef, sidecar: nil) }
        root.prefetchWindow(from: 0, lookahead: 1)
        await hold.open()
        try await world.until { () async in world.requestedFiles.contains("Omega.mp4") }
        _ = await alphaAgain.value
        rootAgain.cancel()

        #expect(world.requestedFiles.sorted() == ["Alpha.mp4", "Alpha.mp4", "Film 1.mp4", "Omega.mp4"])
    }

    @Test("a folder that appears again while its last appearance winds down hands its lookahead over again")
    func reappearingFolderHandsItsLookaheadAgain() async throws {
        let (world, hold) = try await AppWorld.launchSMBOverWAN()
        let (films, firstScreen) = world.showSMBLevel("Films")
        try await world.until { films.media.count == 8 }
        films.prefetchWindow(from: 0, lookahead: 3)
        await hold.awaitArrivals(1)

        world.leave(films, firstScreen)
        let (_, secondScreen) = world.showSMBLevel(films)
        // Polled, not observed: the new appearance must have taken over before its tiles appear.
        try await world.until { () async in films.isOnScreen }
        films.prefetchWindow(from: 0, lookahead: 2)
        films.prefetchWindow(from: 1, lookahead: 2)
        await hold.open()
        await firstScreen.value
        films.prefetchWindow(from: 4, lookahead: 0)
        try await world.until { () async in world.requestedFiles.count == 6 }
        secondScreen.cancel()

        #expect(world.requestedFiles.sorted() == [
            "Film 1.mp4", "Film 1.mp4", "Film 2.mp4", "Film 3.mp4", "Film 4.mp4", "Film 5.mp4",
        ])
    }
}
