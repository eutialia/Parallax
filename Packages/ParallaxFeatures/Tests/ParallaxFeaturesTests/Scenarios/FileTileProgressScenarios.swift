import CoreGraphics
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxJellyfin
import ParallaxPlaybackTestSupport
import Testing

/// What a film on a share shows in its folder once it has been watched: the picture where it was
/// stopped, how far it got, and the check once it is done.
@MainActor
@Suite("A watched film's tile on a share", .timeLimit(.minutes(2)))
struct FileTileProgressScenarios {
    /// Twelve seconds at 24 frames a second with a keyframe every two, each picture carrying its
    /// own number: AVPlayer reads it as stored.
    private nonisolated static let directFilm = "numbered-h264.mp4"
    /// The same pictures for a minute in Matroska, which the bridge delivers.
    private nonisolated static let bridgedFilm = "numbered-h264-silent.mkv"
    /// Six seconds over 1.4 MB, so its open leaves blocks of it unread.
    private static let wideFilm = "four-audio-tracks.mkv"

    @Test("When I close a film on a share partway through, its tile in the folder still on screen changes to the keyframe at or before where I stopped",
          arguments: [
            (Share.smb, directFilm, 12.0, 8.5, 192), (.smb, bridgedFilm, 60, 30.5, 720), (.webDAV, directFilm, 12, 8.5, 192),
          ])
    func closingPartwayShowsTheStoppedKeyframe(share: Share, file: String, length: Double, stop: Double, keyframe: Int) async throws {
        let dav = FakeWebDAVServer()
        let (world, folder, film) = try await share.list(["Film.\(Self.ext(file))": try Self.fixture(file)], on: dav)
        let unwatched = await folder.tile(for: film)
        #expect(try Self.number(of: unwatched.artwork) == (file == Self.bridgedFilm ? 48 : 0))

        folder.play(film)
        _ = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(stop), of: .seconds(length))
        let revision = folder.tileRevision
        try await world.closePlayerAndSlideOut()

        #expect(folder.tileRevision != revision)
        let watched = await folder.tile(for: film)
        #expect(try Self.number(of: watched.artwork) == keyframe)
        #expect(watched.artwork != unwatched.artwork)
        withExtendedLifetime(dav) {}
    }

    @Test("Closing a film within its first 5 seconds, or before it played at all, leaves its tile's picture as it was",
          arguments: [Duration?.some(.seconds(3)), nil])
    func aGlanceLeavesThePicture(stop: Duration?) async throws {
        let (world, folder, film) = try await Share.smb.list(["Film.mp4": try Self.fixture(Self.directFilm)])
        let unwatched = await folder.tile(for: film)

        folder.play(film)
        _ = try await world.openPlayer()
        if let stop { try await world.streamPlays(at: stop, of: .seconds(12)) }
        try await world.closePlayerAndSlideOut()

        let after = await folder.tile(for: film)
        #expect(after == unwatched)
        #expect(world.thumbnailFiles.allSatisfy { !$0.contains("-resume-") })
    }

    @Test("When the share stops answering while the stopped picture is read, the read gives up at 10 seconds and the tile keeps its picture")
    func aStalledReadGivesUpAtItsCeiling() async throws {
        // Bridged and opened on blocks 0, 3 and 5; the keyframe at 5 s, where it stops, is in
        // block 4, which only the stopped picture reads.
        let (world, folder, film) = try await Share.smb.list(["Film.mkv": try Self.fixture(Self.wideFilm)])
        let unwatched = await folder.tile(for: film)
        folder.play(film)
        _ = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(5.2), of: .seconds(6))
        let revision = folder.tileRevision

        let readsBefore = await world.nas.fileGate.arrivalCount
        await world.nas.fileGate.close()
        let closing = world.dismissPlayer()
        try await world.clock.waitForSleep(dueIn: .seconds(10))
        await world.nas.fileGate.awaitArrivals(readsBefore + 1)
        world.clock.advance(by: .seconds(10) - .milliseconds(1))
        #expect(world.clock.pendingSleeps.contains(.milliseconds(1)))
        #expect(folder.tileRevision == revision)

        world.clock.advance(by: .milliseconds(1))
        try await world.until { folder.tileRevision != revision }
        await world.nas.fileGate.open()
        await closing.value

        let after = await folder.tile(for: film)
        #expect(after.artwork == unwatched.artwork)
        #expect(world.thumbnailFiles.allSatisfy { !$0.contains("-resume-") })
    }

    @Test("When I close a film on a share partway through, its tile shows a bar at the fraction watched, the minutes left in place of its length, and VoiceOver reads how much is watched")
    func closingPartwayShowsTheBar() async throws {
        let (world, folder, film) = try await Share.smb.list(["Film.mp4": try Self.fixture(Self.directFilm)])
        let unwatched = await folder.tile(for: film)
        #expect(unwatched.text.line?.trailing == "<1m")

        folder.play(film)
        _ = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(3000), of: .seconds(6000))
        try await world.closePlayerAndSlideOut()

        let tile = await folder.tile(for: film)
        #expect(tile.text.footer?.progress == 0.5)
        #expect(tile.text.line?.trailing == "50 min left")
        #expect(tile.badge == .none)
        #expect(tile.badge.accessibilityValue(beside: tile.text.footer) == "50% watched")
    }

    @Test("A position saved before lengths were saved with it takes its bar's length from the film's thumbnail")
    func anOldPositionUsesTheThumbnailsLength() async throws {
        let saved = "\(AppWorld.smbRef.id.rawValue)\n\(FileSource.itemID(share: "Media", path: "Film.mp4").rawValue)"
        let (_, folder, film) = try await Share.smb.list(
            ["Film.mp4": try Self.fixture(Self.directFilm)], savedDefaults: ["file.resume.v2": [saved: ["pos": 6.0, "at": 0.0]]])

        let tile = await folder.tile(for: film)

        #expect(tile.text.footer?.progress == 0.5)
        #expect(tile.text.line?.trailing == "1 min left")
    }

    @Test("A film that plays to its end, or is closed past 95% of its length, shows the check and its own thumbnail again, with no bar",
          arguments: [true, false])
    func aFinishedFilmShowsTheCheck(playsToTheEnd: Bool) async throws {
        let (world, folder, film) = try await Share.smb.list(["Film.mp4": try Self.fixture(Self.directFilm)])
        let unwatched = await folder.tile(for: film)
        try await Self.watch(film, in: folder, world, to: .seconds(8.5))
        let stopped = await folder.tile(for: film)
        #expect(try Self.number(of: stopped.artwork) == 192)

        folder.play(film)
        _ = try await world.openPlayer()
        if playsToTheEnd {
            // Short of 95%, as when a header overstates the length, so only the end finishes it.
            try await world.streamPlays(at: .seconds(9.5), of: .seconds(12))
            world.streamEnds()
            try await world.until { world.app.playback.request == nil }
        } else {
            try await world.streamPlays(at: .seconds(11.5), of: .seconds(12))
        }
        try await world.closePlayerAndSlideOut()

        let finished = await folder.tile(for: film)
        #expect(finished.badge == .watched)
        #expect(finished.text.footer == nil)
        #expect(finished.text.line?.trailing == "<1m")
        #expect(finished.artwork == unwatched.artwork)
        #expect(finished.badge.accessibilityValue(beside: finished.text.footer) == "Watched")
    }

    @Test("A finished film watched again and closed partway shows the bar and the new picture instead of the check, and keeps only that picture")
    func aRewatchedFilmShowsTheBarAgain() async throws {
        let (world, folder, film) = try await Share.smb.list(["Film.mp4": try Self.fixture(Self.directFilm)])
        try await Self.watch(film, in: folder, world, to: .seconds(8.5))
        try await Self.watch(film, in: folder, world, to: .seconds(11.5))
        let finished = await folder.tile(for: film)
        #expect(finished.badge == .watched)

        try await Self.watch(film, in: folder, world, to: .seconds(6.5))

        let rewatched = await folder.tile(for: film)
        #expect(rewatched.badge == .none)
        #expect(rewatched.text.footer?.progress == 6.5 / 12)
        #expect(try Self.number(of: rewatched.artwork) == 144)
        #expect(world.thumbnailFiles.filter { $0.contains("-resume-") }.count == 1)
    }

    @Test("A finished film opened again and closed within its first 5 seconds keeps its check")
    func aGlanceKeepsAFilmFinished() async throws {
        let (world, folder, film) = try await Share.smb.list(["Film.mp4": try Self.fixture(Self.directFilm)])
        try await Self.watch(film, in: folder, world, to: .seconds(11.5))
        let finished = await folder.tile(for: film)
        #expect(finished.badge == .watched)

        try await Self.watch(film, in: folder, world, to: .seconds(3))

        let after = await folder.tile(for: film)
        #expect(after == finished)
    }

    /// Played before its tile was ever read, as a film tapped before its thumbnail arrived is: the
    /// stopped picture is kept before anything knows the tile is a poster.
    @Test("A film whose tile is a poster, an image beside it or its own cover art, keeps the poster with the bar on it after being watched partway",
          arguments: [(true, 320, 180), (false, 300, 450)])
    func aPosterStays(posterBeside: Bool, width: Int, height: Int) async throws {
        let files = posterBeside
            ? ["Film.mp4": try Self.fixture(Self.directFilm), "Film-poster.jpg": TestFrames.scene]
            : ["Film.mp4": try Self.fixture("numbered-h264-cover.mp4")]
        let (world, folder, film) = try await Share.smb.list(files)

        try await Self.watch(film, in: folder, world, to: .seconds(6))
        #expect(world.thumbnailFiles.contains { $0.contains("-resume-") })

        let watched = await folder.tile(for: film)
        let picture = try Self.picture(of: watched.artwork)
        #expect((picture.width, picture.height) == (width, height))
        #expect(watched.text.footer?.progress == 0.5)
    }

    /// A film shown as a frame, as its cover art, and beside a poster.
    private nonisolated static let earlierThumbnails: [(film: String, posterBeside: Bool, number: Int?, size: (Int, Int), kind: String)] = [
        (directFilm, false, 144, (160, 90), "frame"), ("numbered-h264-cover.mp4", false, nil, (300, 450), "poster"),
        (directFilm, true, nil, (320, 180), "poster"),
    ]

    @Test("A film whose thumbnail was made before this version shows the picture where it stopped when that thumbnail is a frame of it, and keeps it when it is a poster",
          arguments: earlierThumbnails)
    func anEarlierThumbnailIsLearnedOnce(earlier: (film: String, posterBeside: Bool, number: Int?, size: (Int, Int), kind: String)) async throws {
        let files = ["Film.mp4": try Self.fixture(earlier.film)]
            .merging(earlier.posterBeside ? ["Film-poster.jpg": TestFrames.scene] : [:]) { $1 }
        let (world, folder, film) = try await Share.smb.list(files)
        _ = await folder.tile(for: film)
        try Self.forgetThumbnailKinds(in: world)

        try await Self.watch(film, in: folder, world, to: .seconds(6))

        let watched = await folder.tile(for: film)
        let picture = try Self.picture(of: watched.artwork)
        if let number = earlier.number { #expect(picture.number == number) }
        #expect((picture.width, picture.height) == earlier.size)
        #expect(watched.text.footer?.progress == 0.5)
        #expect(world.thumbnailFiles.filter { $0.hasSuffix(".frame") || $0.hasSuffix(".poster") }.map { Self.ext($0) } == [earlier.kind])

        let readsBefore = await world.nas.fileGate.arrivalCount
        #expect(await folder.tile(for: film) == watched)
        #expect(await world.nas.fileGate.arrivalCount == readsBefore)
    }

    @Test("When the share stops answering while a poster beside a film, made before this version, is read again, the poster stays")
    func aStalledPosterReadKeepsThePoster() async throws {
        let (world, folder, film) = try await Share.smb.list(
            ["Film.mp4": try Self.fixture(Self.directFilm), "Film-poster.jpg": TestFrames.scene])
        _ = await folder.tile(for: film)
        try Self.forgetThumbnailKinds(in: world)
        try await Self.watch(film, in: folder, world, to: .seconds(6))

        let readsBefore = await world.nas.fileGate.arrivalCount
        await world.nas.fileGate.close()
        let reading = Task { await folder.tile(for: film) }
        await world.nas.fileGate.awaitArrivals(readsBefore + 1)
        try await world.clock.waitForSleep(dueIn: .seconds(10))
        world.clock.advance(by: .seconds(10))
        await world.nas.fileGate.open()

        let picture = try Self.picture(of: await reading.value.artwork)
        #expect((picture.width, picture.height) == (320, 180))
        #expect(!world.thumbnailFiles.contains { $0.hasSuffix(".frame") })
    }

    @Test("A film watched before its thumbnail was made, shown while the share stops answering, gives up once at 15 seconds and shows its bar with no picture")
    func aMissingThumbnailIsMadeOnce() async throws {
        let (world, folder, film) = try await Share.smb.list(["Film.mp4": try Self.fixture(Self.directFilm)])
        try await Self.watch(film, in: folder, world, to: .seconds(6))

        await world.nas.fileGate.close()
        let reading = Task { await folder.tile(for: film) }
        try await world.clock.waitForSleep(dueIn: .seconds(15))
        world.clock.advance(by: .seconds(15))
        await world.nas.fileGate.open()

        let tile = await reading.value
        #expect(tile.artwork == .none)
        #expect(tile.text.footer?.progress == 0.5)
    }

    /// Leaves the thumbnails as the version before this one did: nothing says what each shows.
    private static func forgetThumbnailKinds(in world: AppWorld) throws {
        let markers = world.thumbnailFiles.filter { $0.hasSuffix(".frame") || $0.hasSuffix(".poster") }
        #expect(!markers.isEmpty)
        for marker in markers {
            try FileManager.default.removeItem(at: world.thumbnailCacheDirectory.appending(path: marker))
        }
    }

    @Test("Clearing the thumbnails drops the stopped pictures too, so the tile shows the film's own thumbnail again, with its bar")
    func clearingThumbnailsDropsStoppedPictures() async throws {
        let (world, folder, film) = try await Share.smb.list(["Film.mp4": try Self.fixture(Self.directFilm)])
        try await Self.watch(film, in: folder, world, to: .seconds(8.5))
        let stopped = await folder.tile(for: film)
        #expect(try Self.number(of: stopped.artwork) == 192)

        await world.app.makeThumbnailCache().clear()

        let cleared = await folder.tile(for: film)
        #expect(try Self.number(of: cleared.artwork) == 0)
        #expect(cleared.text.footer?.progress == 8.5 / 12)
    }

    // MARK: - Helpers

    enum Share: CustomTestStringConvertible, Sendable {
        case smb, webDAV

        var testDescription: String { self == .smb ? "SMB" : "WebDAV" }

        /// A share holding `files` at its root, launched and open on screen, with the one film in it.
        @MainActor
        /// `dav` is the WebDAV server, which the caller keeps for as long as the share is played.
        func list(
            _ files: [String: Data], savedDefaults: [String: Any] = [:], on dav: FakeWebDAVServer = FakeWebDAVServer()
        ) async throws -> (AppWorld, FileBrowseViewModel, Item) {
            let world: AppWorld
            let folder: FileBrowseViewModel
            switch self {
            case .smb:
                world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")], savedDefaults: savedDefaults)
                world.nas.setFolder(files.keys.sorted().map {
                    FileEntry(name: $0, isDirectory: false, size: Int64(files[$0]!.count), modifiedAt: nil)
                }, share: "Media")
                files.forEach { world.nas.setContents($1, atPath: $0) }
                folder = await world.openFileFolder(AppWorld.smbRef, share: "Media")
            case .webDAV:
                dav.addFolder("Movies")
                files.forEach { dav.addFile("Movies/\($0)", contents: $1) }
                let data = WebDAVServerData(address: dav.address, username: dav.username, folders: ["Movies"])
                world = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")], savedDefaults: savedDefaults)
                folder = await world.openFileFolder(AppWorld.webDAVRef(data), share: "Movies")
            }
            try await world.until { folder.media.count == 1 }
            return (world, folder, folder.media[0])
        }
    }

    /// Plays `film` from `folder` to `position` of its twelve seconds and closes the player.
    private static func watch(_ film: Item, in folder: FileBrowseViewModel, _ world: AppWorld, to position: Duration) async throws {
        folder.play(film)
        _ = try await world.openPlayer()
        try await world.streamPlays(at: position, of: .seconds(12))
        try await world.closePlayerAndSlideOut()
    }

    private static func fixture(_ name: String) throws -> Data {
        let (base, ext) = (String(name[..<name.lastIndex(of: ".")!]), ext(name))
        return try Data(contentsOf: try #require(Bundle.module.url(forResource: "Fixtures/\(base)", withExtension: ext)))
    }

    private static func ext(_ name: String) -> String { String(name[name.index(after: name.lastIndex(of: ".")!)...]) }

    /// The number a numbered picture carries, lowest bit on the left in sixteen squares ten pixels
    /// wide across its middle row, or nil for a picture that is not one.
    private static func number(of artwork: ArtworkSource) throws -> Int? {
        try picture(of: artwork).number
    }

    private static func picture(of artwork: ArtworkSource) throws -> (width: Int, height: Int, number: Int?) {
        guard case .local(let url) = artwork else { throw NoPicture() }
        let image = try #require(decodeThumbnailImage(try Data(contentsOf: url)))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        try #require(drawn)
        let greens = (0..<16).map { Int(pixels[((image.height / 2) * image.width + $0 * 10 + 5) * 4 + 1]) }
        let number = greens.allSatisfy({ $0 < 64 || $0 > 160 })
            ? greens.enumerated().reduce(0) { $0 | ($1.element > 160 ? 1 << $1.offset : 0) }
            : nil
        return (image.width, image.height, number)
    }

    private struct NoPicture: Error {}
}
