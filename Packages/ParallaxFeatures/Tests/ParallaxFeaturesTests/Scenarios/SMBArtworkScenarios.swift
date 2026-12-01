import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxJellyfin
import ParallaxPlaybackTestSupport
import Testing

@MainActor
@Suite("SMB artwork", .timeLimit(.minutes(1)))
struct SMBArtworkScenarios {
    @Test("a poster that never finishes downloading is dropped at its ceiling, and the tile falls back to a frame grab")
    func hungSidecarFallsBackToAFrameGrab() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([
            FileEntry(name: "Heat.mp4", isDirectory: false, size: 4096, modifiedAt: nil),
            FileEntry(name: "Heat-poster.jpg", isDirectory: false, size: 512, modifiedAt: nil),
        ], share: "Media")
        world.nas.setContents(try AppWorld.film())
        let root = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        try await world.until { root.media.count == 1 }
        let heat = root.media[0]
        let poster = try #require(root.artwork[heat.id])

        let listed = await world.nas.operationGate.arrivalCount
        await world.nas.operationGate.close()
        let loading = Task {
            await world.app.services.mediaArtworkProvider.artwork(for: heat, ref: AppWorld.smbRef, sidecar: poster)
        }
        await world.nas.operationGate.awaitArrivals(listed + 1)
        try await world.clock.waitForSleep(dueIn: .seconds(10))
        world.clock.advance(by: .seconds(10))
        try await world.until { await world.nas.operationGate.arrivalCount >= listed + 2 }
        await world.nas.operationGate.open()
        let artwork = await loading.value

        #expect(artwork.duration == AppWorld.filmLength)
        #expect(world.requestedFiles == ["Heat-poster.jpg", "Heat.mp4"])
    }

    @Test("a file's tile reads its name and its size from the listing, and its length once its thumbnail is grabbed")
    func fileTileReadsSizeThenLength() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        // The system's own words for a file's size, which differ by platform ("4 KB", "4 kB").
        let size = Int64(4096).formatted(.byteCount(style: .file))
        let before = TileText.file(heat, duration: nil)
        #expect(before.title == "Heat")
        #expect(before.showsTitleUnderArt)
        #expect(before.line?.leading == size)
        #expect(before.line?.trailing == nil)
        #expect(before.accessibilityLabel == "Heat, \(size)")

        let artwork = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        let after = TileText.file(heat, duration: artwork.duration)

        #expect(after.line?.trailing == "<1m")
        #expect(after.accessibilityLabel == "Heat, \(size), <1m")
        #expect(after.footer == nil)
        #expect(world.requestedFiles == ["Heat.mp4"])
    }

    @Test("a grab whose share stops answering fails at the share's 20-second deadline as the link's fault, so its file is not remembered as failed and the next visit grabs it")
    func silentShareGrabIsNotBlamed() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        let listed = await world.nas.operationGate.arrivalCount
        await world.nas.operationGate.close()

        async let tile = provider.artwork(for: heat, ref: ref, sidecar: nil)
        await world.nas.operationGate.awaitArrivals(listed + 1)
        try await world.clock.waitForSleep(dueIn: .seconds(20))
        #expect(world.clock.pendingSleeps.first == .seconds(20), "something can end the grab before the share's deadline")
        world.clock.advance(by: .seconds(20))
        let artwork = await tile
        await world.nas.operationGate.open()
        let nextVisit = await provider.artwork(for: heat, ref: ref, sidecar: nil)

        #expect(Self.frame(of: artwork) == "none")
        #expect(Self.frame(of: nextVisit) == "picture")
    }

    @Test("a grab whose reads each answer in time but which is still going at its 30-second ceiling gives up there, and its file is remembered as failed, so the next visit reads nothing")
    func slowGrabGivesUpAtItsCeiling() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        // The pool sweeps its idle connections 30 s after the folder's sign-in: a second later, the
        // grab's own 30 s ceiling is the one due then.
        world.clock.advance(by: .seconds(1))
        let read = await world.nas.fileGate.arrivalCount
        await world.nas.fileGate.close()

        let tile = Task { await provider.artwork(for: heat, ref: ref, sidecar: nil) }
        await world.nas.fileGate.awaitArrivals(read + 1)
        try await world.clock.waitForSleep(dueIn: .seconds(30))
        world.clock.advance(by: .seconds(15))
        let asked = await world.nas.operationGate.arrivalCount
        await world.nas.operationGate.close()
        await world.nas.fileGate.open()
        await world.nas.operationGate.awaitArrivals(asked + 1)
        try await world.clock.waitForSleep(dueIn: .seconds(15))
        world.clock.advance(by: .seconds(15))
        await world.nas.operationGate.open()
        let artwork = await tile.value
        let reads = world.nas.readPaths.count
        let nextVisit = await provider.artwork(for: heat, ref: ref, sidecar: nil)

        #expect(Self.frame(of: artwork) == "none")
        #expect(Self.frame(of: nextVisit) == "none")
        #expect(world.nas.readPaths.count == reads)
    }

    @Test("a tile cancelled while its read is stuck finishes at once, and its file is not remembered as failed, so the next visit grabs it")
    func cancelledStuckGrabFinishesAtOnce() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        let listed = await world.nas.operationGate.arrivalCount
        await world.nas.operationGate.close()

        let tile = Task { await provider.artwork(for: heat, ref: ref, sidecar: nil) }
        await world.nas.operationGate.awaitArrivals(listed + 1)
        tile.cancel()
        let artwork = await tile.value
        await world.nas.operationGate.open()
        let nextVisit = await provider.artwork(for: heat, ref: ref, sidecar: nil)

        #expect(Self.frame(of: artwork) == "none")
        #expect(Self.frame(of: nextVisit) == "picture")
    }

    @Test("a thumbnail that finishes or is cancelled hands its connection back, so the next file's thumbnail opens no new one",
          arguments: [false, true])
    func thumbnailReturnsItsConnection(cancelled: Bool) async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        let ran = try await Self.addFile("Ran.mp4", to: world, ref: ref)
        if cancelled { await world.nas.fileGate.close() }
        let first = Task { await provider.artwork(for: heat, ref: ref, sidecar: nil) }
        if cancelled {
            await world.nas.fileGate.awaitArrivals(1)
            first.cancel()
        }
        _ = await first.value
        await world.nas.fileGate.open()
        let signedIn = world.nas.signIns

        let artwork = await provider.artwork(for: ran, ref: ref, sidecar: nil)

        #expect(Self.frame(of: artwork) == "picture")
        #expect(world.nas.signIns == signedIn)
    }

    @Test("after the update, a file whose thumbnail failed under the old route gets one the next time it is on screen")
    func oldRouteFailureIsRetried() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        let marker = try world.leaveOldRouteFailureMarker(for: Self.heatOnDisk(ref))

        let artwork = await provider.artwork(for: heat, ref: ref, sidecar: nil)

        #expect(Self.frame(of: artwork) == "picture")
        #expect(!FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
    }

    @Test("after the update, a thumbnail made before names carried their server is shown without a new grab, and removing its server deletes it")
    func thumbnailFromBeforeServerNamesIsKeptThenDeleted() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        try world.leaveThumbnailFromBeforeServerNames(for: Self.heatOnDisk(ref), frame: TestFrames.scene)

        let artwork = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        #expect(Self.frame(of: artwork) == "scene")
        #expect(artwork.duration == .seconds(42))
        #expect(world.requestedFiles == [])

        await world.app.makeFileServerSettings(id: ref.id, data: ref.data).remove()
        #expect(world.thumbnailFiles == [])
    }

    @Test("a file the share refuses to open shows no artwork and no length, and is remembered as failed, so its tile is not probed again on every scroll")
    func unreadableFileBacksOff() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        world.nas.setFileSizeOutcome(.fails(FileShareError.permissionDenied))

        let artwork = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        let nextScroll = await provider.artwork(for: heat, ref: ref, sidecar: nil)

        #expect(artwork == .none)
        #expect(nextScroll == .none)
        #expect(world.nas.readPaths == ["Heat.mp4"])
    }

    @Test("a file whose frame fails to decode shows no artwork and is not grabbed again within its backoff")
    func undecodableFileBacksOff() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        world.nas.setContents(AppWorld.mp4Bytes)

        let first = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        let withinBackoff = await provider.artwork(for: heat, ref: ref, sidecar: nil)

        #expect(Self.frame(of: first) == "none")
        #expect(Self.frame(of: withinBackoff) == "none")
        #expect(world.requestedFiles == ["Heat.mp4"])
    }

    /// The backoff outlives the process on the failure marker, so a relaunched provider reads it
    /// from disk; the scenario's clock has to drive that read like the in-memory one.
    @Test("a file whose frame failed to decode is grabbed again once its backoff runs out, across a relaunch, and the good frame is cached")
    func backoffRunsOutAcrossARelaunch() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        world.nas.setContents(AppWorld.mp4Bytes)
        let failed = await provider.artwork(for: heat, ref: ref, sidecar: nil)

        await world.relaunch()
        world.nas.setContents(try AppWorld.film())
        let relaunched = world.app.services.mediaArtworkProvider
        let withinBackoff = await relaunched.artwork(for: heat, ref: ref, sidecar: nil)
        world.clock.advance(by: .seconds(180))
        let afterBackoff = await relaunched.artwork(for: heat, ref: ref, sidecar: nil)
        let revisit = await relaunched.artwork(for: heat, ref: ref, sidecar: nil)

        #expect(Self.frame(of: failed) == "none")
        #expect(Self.frame(of: withinBackoff) == "none")
        #expect(Self.frame(of: afterBackoff) == "picture")
        #expect(Self.frame(of: revisit) == "picture")
        #expect(world.requestedFiles == ["Heat.mp4", "Heat.mp4"])
    }

    @Test("a file that fails again after its backoff waits twice as long before the next try")
    func secondFailureDoublesTheBackoff() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        world.nas.setContents(AppWorld.mp4Bytes)
        _ = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        world.clock.advance(by: .seconds(180))
        _ = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        world.nas.setContents(try AppWorld.film())

        await world.relaunch()
        let relaunched = world.app.services.mediaArtworkProvider
        world.clock.advance(by: .seconds(180))
        let afterOneBackoff = await relaunched.artwork(for: heat, ref: ref, sidecar: nil)
        world.clock.advance(by: .seconds(180))
        let afterTwo = await relaunched.artwork(for: heat, ref: ref, sidecar: nil)

        #expect(Self.frame(of: afterOneBackoff) == "none")
        #expect(Self.frame(of: afterTwo) == "picture")
        #expect(world.requestedFiles == ["Heat.mp4", "Heat.mp4", "Heat.mp4"])
    }

    @Test("clearing the thumbnails forgets the files that failed, so after a relaunch they are tried again at once")
    func clearingForgetsFailures() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        world.nas.setContents(AppWorld.mp4Bytes)
        _ = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        world.nas.setContents(try AppWorld.film())

        await world.app.makeThumbnailCache().clear()
        await world.relaunch()
        let retried = await world.app.services.mediaArtworkProvider.artwork(for: heat, ref: ref, sidecar: nil)

        #expect(Self.frame(of: retried) == "picture")
    }

    @Test("a failed file's record is kept for a week, and dropped once a thumbnail is stored after that")
    func failureRecordIsDroppedAfterAWeek() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        let ran = try await Self.addFile("Ran.mp4", to: world, ref: ref)
        world.nas.setContents(AppWorld.mp4Bytes)
        _ = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        world.nas.setContents(try AppWorld.film(), atPath: "Ran.mp4")
        let failureRecords = { world.thumbnailFiles.filter { $0.hasSuffix(".failures") } }
        try #require(failureRecords().count == 1)

        world.clock.advance(by: .seconds(7 * 24 * 3600))
        await world.relaunch()
        _ = await world.app.services.mediaArtworkProvider.artwork(for: ran, ref: ref, sidecar: nil)
        #expect(failureRecords().count == 1)

        world.clock.advance(by: .seconds(1))
        await world.relaunch()
        let third = try await Self.addFile("Kagemusha.mp4", to: world, ref: ref)
        world.nas.setContents(try AppWorld.film(), atPath: "Kagemusha.mp4")
        _ = await world.app.services.mediaArtworkProvider.artwork(for: third, ref: ref, sidecar: nil)
        #expect(failureRecords() == [])
    }

    @Test("after the update, a PNG thumbnail from the builds before HEIC is shown without a new grab")
    func pngFromOlderBuildsIsShown() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        try world.leaveThumbnailFromBeforeServerNames(for: Self.heatOnDisk(ref), frame: TestFrames.scene, as: "png")

        let artwork = await provider.artwork(for: heat, ref: ref, sidecar: nil)

        #expect(Self.frame(of: artwork) == "scene")
        #expect(world.requestedFiles == [])
    }

    @Test("a poster cached by the sidecar tier is served across a relaunch without a re-download")
    func posterSurvivesRelaunch() async throws {
        let ref = AppWorld.smbRef
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([
            FileEntry(name: "Heat.mp4", isDirectory: false, size: 4096, modifiedAt: nil),
            FileEntry(name: "Heat-poster.jpg", isDirectory: false, size: Int64(TestFrames.scene.count), modifiedAt: nil),
        ], share: "Media")
        world.nas.setContents(TestFrames.scene)
        let root = await world.openFileFolder(ref, share: "Media")
        try await world.until { root.media.count == 1 }
        let heat = root.media[0]
        let poster = try #require(root.artwork[heat.id])
        let downloaded = await world.app.services.mediaArtworkProvider.artwork(for: heat, ref: ref, sidecar: poster)
        let reads = world.nas.readPaths.count

        await world.relaunch()
        let relaunched = await world.app.services.mediaArtworkProvider.artwork(for: heat, ref: ref, sidecar: poster)

        #expect(Self.frame(of: downloaded) != "none")
        #expect(downloaded.duration == nil)
        #expect(relaunched.source == downloaded.source)
        #expect(relaunched.duration == nil)
        #expect(world.nas.readPaths.count == reads)
        #expect(!world.requestedFiles.contains("Heat.mp4"))
    }

    @Test("a thumbnail scrolled past in the folder on screen still finishes while the backlog has room; files the viewport never neared are not fetched")
    func scrollingPastKeepsTheFolderWork() async throws {
        let (world, hold) = try await AppWorld.launchSMBOverWAN()
        let provider = world.app.services.mediaArtworkProvider
        let (films, filmsScreen) = world.showSMBLevel("Films")
        try await world.until { films.media.count == 8 }

        films.prefetchWindow(from: 0, lookahead: 3)
        await hold.awaitArrivals(1)
        let firstFilm = Task { await provider.artwork(for: films.media[0], ref: AppWorld.smbRef, sidecar: nil) }
        films.prefetchWindow(from: 5, lookahead: 3)
        let sixthFilm = Task { await provider.artwork(for: films.media[5], ref: AppWorld.smbRef, sidecar: nil) }
        firstFilm.cancel()
        sixthFilm.cancel()
        await hold.open()
        try await world.until { () async in world.requestedFiles.count == 7 }
        filmsScreen.cancel()

        #expect(world.requestedFiles.sorted() == [
            "Film 1.mp4", "Film 2.mp4", "Film 3.mp4", "Film 4.mp4", "Film 6.mp4", "Film 7.mp4", "Film 8.mp4",
        ])
    }

    /// The Heat that `openHeat` lists, as the thumbnail cache names it.
    private static func heatOnDisk(_ ref: FileServerRef) -> AppWorld.ListedFile {
        AppWorld.ListedFile(ref: ref, path: "Heat.mp4", size: 4096)
    }

    private static func addFile(_ name: String, to world: AppWorld, ref: FileServerRef) async throws -> Item {
        world.nas.setFolder([
            FileEntry(name: "Heat.mp4", isDirectory: false, size: 4096, modifiedAt: nil),
            FileEntry(name: name, isDirectory: false, size: 4096, modifiedAt: nil),
        ], share: "Media")
        let root = await world.openFileFolder(ref, share: "Media")
        try await world.until { root.media.count == 2 }
        return try #require(root.media.first { "\($0.id)".contains(name) })
    }

    // Changed: the confirmation said Clear removes SMB thumbnails, and it removes WebDAV's too.
    @Test("The storage card shows what the generated thumbnails take, and clearing them leaves it Empty and the next visit grabs again")
    func storageCardClears() async throws {
        let (world, provider, heat, ref) = try await Self.openHeat()
        _ = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        let card = world.app.makeThumbnailCache()
        #expect(card.sizeLabel == "Calculating…")
        #expect(card.clearMessage == "Removes the thumbnails and durations Parallax generated for files on your file servers. They regenerate as you browse.")

        await card.measure()
        #expect(!["Calculating…", "Clearing…", "Empty"].contains(card.sizeLabel))

        await card.clear()
        #expect(card.sizeLabel == "Empty")
        #expect(world.thumbnailFiles == [])
        let regrabbed = await provider.artwork(for: heat, ref: ref, sidecar: nil)
        #expect(Self.frame(of: regrabbed) == "picture")
        #expect(world.requestedFiles == ["Heat.mp4", "Heat.mp4"])
    }

    private static func openHeat() async throws -> (AppWorld, MediaArtworkProvider, Item, FileServerRef) {
        let ref = AppWorld.smbRef
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([
            FileEntry(name: "Heat.mp4", isDirectory: false, size: 4096, modifiedAt: nil),
        ], share: "Media")
        world.nas.setContents(try AppWorld.film())
        let root = await world.openFileFolder(ref, share: "Media")
        try await world.until { root.media.count == 1 }
        return (world, world.app.services.mediaArtworkProvider, root.media[0], ref)
    }

    /// What the tile shows: "scene" for the test frame left on disk, "picture" for any other image,
    /// "unreadable" for a file that is not one, or "none".
    static func frame(of artwork: MediaArtwork) -> String {
        guard case .local(let url) = artwork.source else { return "none" }
        guard let data = try? Data(contentsOf: url) else { return "unreadable" }
        if data == TestFrames.scene { return "scene" }
        return decodeThumbnailImage(data) == nil ? "unreadable" : "picture"
    }
}

extension AppWorld {
    /// A share whose root holds a Films folder plus Alpha and Omega, with Film 1 to Film 8 listed in
    /// that order inside Films, each holding the film. The NAS answers slowly enough to class as
    /// WAN, so one thumbnail generates at a time; the returned gate is closed, and parks each
    /// grab at its first request of its file while folders still list.
    static func launchSMBOverWAN() async throws -> (AppWorld, AsyncGate) {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setLatency(.milliseconds(400), host: AppWorld.smbServer.host)
        world.nas.setFolder([
            FileEntry(name: "Films", isDirectory: true, size: 0, modifiedAt: nil),
            FileEntry(name: "Alpha.mp4", isDirectory: false, size: 4096, modifiedAt: Date(timeIntervalSince1970: 2)),
            FileEntry(name: "Omega.mp4", isDirectory: false, size: 4096, modifiedAt: Date(timeIntervalSince1970: 1)),
        ], share: "Media")
        world.nas.setFolder((1...8).map {
            FileEntry(name: "Film \($0).mp4", isDirectory: false, size: 4096, modifiedAt: Date(timeIntervalSince1970: TimeInterval(100 - $0)))
        }, share: "Media", path: "Films")
        world.nas.setContents(try AppWorld.film())
        await world.nas.fileGate.close()
        return (world, world.nas.fileGate)
    }

    /// Puts a level of the Media share on screen, as `FileBrowseView`'s `.task` does. Cancelling the
    /// returned task is SwiftUI taking the level off screen.
    func showSMBLevel(_ path: String) -> (FileBrowseViewModel, Task<Void, Never>) {
        showSMBLevel(app.makeFileBrowse(FileBrowsePath(ref: AppWorld.smbRef, share: "Media", path: path)))
    }

    /// Puts an already built level back on screen, as popping back to it does.
    func showSMBLevel(_ level: FileBrowseViewModel) -> (FileBrowseViewModel, Task<Void, Never>) {
        (level, Task { await level.appear() })
    }

    /// Takes a level off screen the way pushing past it or popping it does: SwiftUI cancels its
    /// `.task` and runs its `onDisappear`.
    func leave(_ level: FileBrowseViewModel, _ screen: Task<Void, Never>) {
        screen.cancel()
        level.disappear()
    }

    /// The files opened, in order: one per poster read or grab, as nothing else in these scenarios
    /// opens a file.
    var requestedFiles: [String] { nas.openedPaths.map { ($0 as NSString).lastPathComponent } }
}
