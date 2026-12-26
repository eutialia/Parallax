import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import Testing
import UniformTypeIdentifiers

/// Scrub preview thumbnails for Jellyfin items with trickplay and videos played from SMB or WebDAV shares.
@MainActor
@Suite("Scrub preview thumbnails", .timeLimit(.minutes(2)))
struct ScrubPreviewScenarios {
    private static let surface = CGSize(width: 900, height: 400)
    private static let rightThird = CGPoint(x: 800, y: 200)

    // MARK: - Helpers

    private static func fixture(_ name: String, _ ext: String) throws -> Data {
        try Data(contentsOf: try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: ext)))
    }

    /// Encodes a `tileWidth × tileHeight` sprite sheet where each cell is painted its own solid RGB
    /// color (0...255), so a test can verify both the tile fetched and the exact cropped cell.
    static func spriteSheet(
        cellWidth: Int, cellHeight: Int, tileWidth: Int, tileHeight: Int,
        colors: [(r: UInt8, g: UInt8, b: UInt8)]
    ) throws -> Data {
        let totalW = cellWidth * tileWidth
        let totalH = cellHeight * tileHeight
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(
            data: nil, width: totalW, height: totalH, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for (i, c) in colors.enumerated() where i < tileWidth * tileHeight {
            let col = i % tileWidth
            let row = i / tileWidth
            // CGContext origin is bottom-left; top-left row 0 sits at y = totalH - cellHeight.
            let y = totalH - (row + 1) * cellHeight
            ctx.setFillColor(
                red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1
            )
            ctx.fill(CGRect(x: col * cellWidth, y: y, width: cellWidth, height: cellHeight))
        }
        let image = try #require(ctx.makeImage())
        let bytes = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        try #require(CGImageDestinationFinalize(dest))
        return bytes as Data
    }

    static func centerRGB(of image: CGImage) throws -> (r: Int, g: Int, b: Int) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ok = pixel.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            let cx = image.width / 2
            let cy = image.height / 2
            guard let one = image.cropping(to: CGRect(x: cx, y: cy, width: 1, height: 1)) else { return false }
            ctx.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        try #require(ok)
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    private static func pixelSignature(of image: CGImage) throws -> Data {
        let size = 8
        var bytes = Data(count: size * size * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        try #require(ok)
        return bytes
    }

    static func expectColor(_ image: CGImage, closeTo expected: (r: UInt8, g: UInt8, b: UInt8)) throws {
        let actual = try centerRGB(of: image)
        #expect(
            abs(actual.r - Int(expected.r)) <= 8
                && abs(actual.g - Int(expected.g)) <= 8
                && abs(actual.b - Int(expected.b)) <= 8,
            "expected \(expected), got \(actual)"
        )
    }

    private static func trickplayRequests(on server: FakeJellyfinServer) -> [FakeJellyfinServer.ReceivedRequest] {
        server.trickplayRequests
    }

    private func openJellyfinMovie(
        _ server: FakeJellyfinServer, title: String = "Heat", duration: Duration = .seconds(60)
    ) async throws -> (AppWorld, PlayerViewModel, PlayerTouchControls) {
        let world = try await AppWorld.launch(signedIn: [(server, "ana")])
        try await world.play(title, on: server)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(5), of: duration)
        let controls = world.touchControls(for: player)
        return (world, player, controls)
    }

    static let red: (r: UInt8, g: UInt8, b: UInt8) = (220, 40, 40)
    static let green: (r: UInt8, g: UInt8, b: UInt8) = (40, 200, 60)
    static let blue: (r: UInt8, g: UInt8, b: UInt8) = (40, 90, 230)
    static let yellow: (r: UInt8, g: UInt8, b: UInt8) = (235, 210, 40)
    private static let purple: (r: UInt8, g: UInt8, b: UInt8) = (170, 50, 210)
    private static let cyan: (r: UInt8, g: UInt8, b: UInt8) = (40, 210, 220)

    // MARK: - Jellyfin trickplay

    @Test("When I drag the scrub bar on a Jellyfin movie that has trickplay, the preview shows the thumbnail for the target time, cropped from the server's sprite sheet")
    func jellyfinDragShowsCroppedThumbnail() async throws {
        let tile0 = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.red, Self.green, Self.blue, Self.yellow]
        )
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 4, intervalMilliseconds: 10_000, tiles: [0: tile0]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(40))

        // 25 s / 40 s = 0.625 -> thumbnail index 2 (row 1, col 0 -> blue).
        controls.scrubDragged(to: 25.0 / 40.0)
        try await world.until { player.scrubPreview?.image != nil }

        let preview = try #require(player.scrubPreview)
        let image = try #require(preview.image)
        #expect(abs(preview.aspectRatio - 160.0 / 90.0) < 0.01)
        #expect(image.width == 160 && image.height == 90)
        try Self.expectColor(image, closeTo: Self.blue)
        await world.closePlayer()
    }

    @Test("When I scrub across a sprite-sheet boundary on Jellyfin, the preview fetches the next tile and shows the thumbnail from that tile")
    func jellyfinScrubAcrossTileBoundaryFetchesNextTile() async throws {
        let tile0 = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.red, Self.green, Self.blue, Self.yellow]
        )
        let tile1 = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.purple, Self.cyan]
        )
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 6, intervalMilliseconds: 10_000, tiles: [0: tile0, 1: tile1]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(60))

        controls.scrubDragged(to: 15.0 / 60.0)
        try await world.until { player.scrubPreview?.image != nil }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.green)

        let previousImage = player.scrubPreview?.image
        controls.scrubDragged(to: 45.0 / 60.0)
        try await world.until { player.scrubPreview?.image != nil && player.scrubPreview?.image !== previousImage }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.purple)
        #expect(Self.trickplayRequests(on: den).count == 2)
        await world.closePlayer()
    }

    @Test("Scrubbing to another timestamp inside a sprite sheet already fetched shows its thumbnail without fetching the tile again")
    func jellyfinSameTileHitsCache() async throws {
        let tile0 = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.red, Self.green, Self.blue, Self.yellow]
        )
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 4, intervalMilliseconds: 10_000, tiles: [0: tile0]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(40))

        controls.scrubDragged(to: 5.0 / 40.0)
        try await world.until { player.scrubPreview?.image != nil }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.red)
        #expect(Self.trickplayRequests(on: den).count == 1)

        // Move to cell 2 on the same tile: updates synchronously with zero extra HTTP fetches.
        controls.scrubDragged(to: 25.0 / 40.0)
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)
        #expect(Self.trickplayRequests(on: den).count == 1)
        await world.closePlayer()
    }

    @Test("When I scrub past the last thumbnail timestamp or at 0:00, the preview clamps to the last or first thumbnail without requesting an out-of-range tile")
    func jellyfinClampsAtStartAndEnd() async throws {
        let tile0 = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.red, Self.green, Self.blue, Self.yellow]
        )
        let tile1 = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.purple]
        )
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 5, intervalMilliseconds: 10_000, tiles: [0: tile0, 1: tile1]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(60))

        controls.scrubDragged(to: 0.0)
        try await world.until { player.scrubPreview?.image != nil }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.red)

        let firstImage = player.scrubPreview?.image
        controls.scrubDragged(to: 58.0 / 60.0)
        try await world.until { player.scrubPreview?.image != nil && player.scrubPreview?.image !== firstImage }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.purple)
        #expect(!Self.trickplayRequests(on: den).contains { $0.path.hasSuffix("/2.jpg") })
        await world.closePlayer()
    }

    @Test("When a Jellyfin server offers multiple trickplay resolutions, the player fetches the resolution suited to the display rather than the lowest one")
    func jellyfinPicksDisplayResolution() async throws {
        let small = try Self.spriteSheet(cellWidth: 320, cellHeight: 180, tileWidth: 1, tileHeight: 1, colors: [Self.red])
        let large = try Self.spriteSheet(cellWidth: 640, cellHeight: 360, tileWidth: 1, tileHeight: 1, colors: [Self.green])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 320, height: 180, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 1, intervalMilliseconds: 10_000, tiles: [0: small]),
                .init(width: 640, height: 360, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 1, intervalMilliseconds: 10_000, tiles: [0: large]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(60))

        // 288 px card height × 16:9 ≈ 512 px wide -> picks 640 over 320.
        player.previewTargetPixelHeight = 288
        controls.scrubDragged(to: 0.1)
        try await world.until { player.scrubPreview?.image != nil }
        #expect(player.scrubPreview?.image?.width == 640)
        #expect(Self.trickplayRequests(on: den).allSatisfy { $0.path.contains("/Trickplay/640/") })
        await world.closePlayer()
    }

    @Test("On a multi-version Jellyfin item, the player uses the trickplay set for the playing media source, and shows no preview card when that media source has none")
    func jellyfinMatchesPlayingMediaSource() async throws {
        let tile = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.red])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(mediaSourceID: "other-version-source", width: 160, height: 90, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 1, intervalMilliseconds: 10_000, tiles: [0: tile]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(60))

        controls.scrubDragged(to: 0.25)
        for _ in 0..<10 { await Task.yield() }
        #expect(player.scrubPreview == nil)
        #expect(Self.trickplayRequests(on: den).isEmpty)
        await world.closePlayer()
    }

    @Test("When a Jellyfin item has no trickplay data, dragging the scrub bar shows no preview card and no placeholder box, leaving the timestamp and chapter bubble as before")
    func jellyfinWithoutTrickplayShowsNoCard() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .chapters(of: "Heat", [("Opening", 0), ("Chase", 20)])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(60))

        controls.scrubDragged(to: 0.5)
        #expect(player.scrubPreview == nil)
        #expect(player.timeReadout.bubbleTime == "0:30")
        #expect(player.timeReadout.bubbleChapter == "Chapter 2 · Chase")
        #expect(Self.trickplayRequests(on: den).isEmpty)
        await world.closePlayer()
    }

    @Test("When a Jellyfin trickplay tile request fails, playback is unaffected and the preview keeps the last shown frame")
    func jellyfinTileFailureKeepsLastFrame() async throws {
        let tile0 = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.red, Self.green, Self.blue, Self.yellow]
        )
        // Tile 1 is intentionally omitted so FakeJellyfinServer answers 404.
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 6, intervalMilliseconds: 10_000, tiles: [0: tile0]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(60))

        controls.scrubDragged(to: 5.0 / 60.0)
        try await world.until { player.scrubPreview?.image != nil }
        let keptImage = try #require(player.scrubPreview?.image)
        try Self.expectColor(keptImage, closeTo: Self.red)

        // Trigger tile 1 (404). Hold the response first so we can observe it complete cleanly.
        den.holdResponses(to: .trickplay)
        controls.scrubDragged(to: 45.0 / 60.0)
        try await world.until { den.heldResponseCount == 1 }
        den.releaseResponses()
        // A held request reaches the server's log only once its released reply is computed, on
        // the loading thread.
        try await world.until { Self.trickplayRequests(on: den).count == 2 }
        #expect(player.phase == .playing)
        #expect(player.scrubPreview?.image === keptImage)

        // Scrubbing again inside the same 404 tile must not re-fetch it.
        let requestsBeforeRetry = Self.trickplayRequests(on: den).count
        controls.scrubDragged(to: 55.0 / 60.0)
        // A re-fetch would be sent a beat later; waiting this out is what lets "no new request"
        // mean something.
        try await Task.sleep(for: .milliseconds(30))
        #expect(player.scrubPreview?.image === keptImage)
        #expect(Self.trickplayRequests(on: den).count == requestsBeforeRetry)

        // Scrubbing back onto tile 0 still works.
        controls.scrubDragged(to: 25.0 / 60.0)
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)
        await world.closePlayer()
    }

    @Test("When the connection drops as a trickplay tile is asked for, scrubbing there once it is back asks again and shows the thumbnail")
    func droppedTileIsAskedForAgain() async throws {
        let tile = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.red, Self.green, Self.blue, Self.yellow]
        )
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 4, intervalMilliseconds: 10_000, tiles: [0: tile]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(40))
        den.holdResponses(to: .trickplay)
        controls.scrubDragged(to: 5.0 / 40.0)
        try await world.until { den.heldResponseCount == 1 }
        den.goOffline(failingWith: .networkConnectionLost)
        den.releaseResponses()
        try await world.until { den.heldResponseCount == 0 }
        try await Task.sleep(for: .milliseconds(30))
        den.comeBackOnline()

        controls.scrubDragged(to: 25.0 / 40.0)
        try await world.until { player.scrubPreview?.image != nil }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)
        await world.closePlayer()
    }

    @Test("Switching audio or subtitle tracks keeps trickplay working for the same item")
    func jellyfinTrackReloadKeepsTrickplay() async throws {
        let tile0 = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.red, Self.green, Self.blue, Self.yellow]
        )
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .streams("Heat", by: .transcode, audio: [
                .init(language: "eng", title: "English"),
                .init(language: "jpn", title: "Japanese"),
            ])
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 4, intervalMilliseconds: 10_000, tiles: [0: tile0]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(40))

        controls.scrubDragged(to: 5.0 / 40.0)
        try await world.until { player.scrubPreview?.image != nil }
        controls.scrubEnded(at: 5.0 / 40.0)
        try await world.until { player.scrubPreview == nil }

        // Switch audio track -> reloads transcode stream.
        let secondAudio = try #require(player.availableAudioTracks.last)
        await player.selectAudioTrack(secondAudio)
        try await world.streamPlays(at: .seconds(5), of: .seconds(40))

        controls.scrubDragged(to: 25.0 / 40.0)
        // Frame 1 seeds with the cached playback position (5 s, red) while cell 2 (blue) extracts.
        let seed = player.scrubPreview?.image
        try await world.until { player.scrubPreview?.image != nil && player.scrubPreview?.image !== seed }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)
        // Same compressed tile was preserved across the reload: still only 1 fetch.
        #expect(Self.trickplayRequests(on: den).count == 1)
        await world.closePlayer()
    }

    // MARK: - SMB and WebDAV on-demand keyframe preview

    @Test("When I drag the scrub bar on a bridged file from an SMB or WebDAV share, the preview shows the decoded keyframe near the target time")
    func fileShareBridgedDragShowsDecodedKeyframe() async throws {
        // SMB bridged MKV: verify valid preview dimensions and aspect ratio.
        let mkv = try Self.fixture("chaptered", "mkv")
        let smbWorld = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await smbWorld.playSMBFilm(named: "Heat.mkv", contents: mkv)
        let smbPlayer = try await smbWorld.openPlayer()
        try await smbWorld.streamPlays(at: .zero, of: .seconds(3))
        let smbControls = smbWorld.touchControls(for: smbPlayer)

        smbControls.scrubDragged(to: 0.5)
        try await smbWorld.until { smbPlayer.scrubPreview?.image != nil }
        let smbPreview = try #require(smbPlayer.scrubPreview)
        #expect(smbPreview.aspectRatio > 0)
        #expect((smbPreview.image?.width ?? 0) > 0 && (smbPreview.image?.height ?? 0) > 0)
        await smbWorld.closePlayer()

        // WebDAV bridged file with distinct numbered frames: verify two scrub positions produce
        // distinct decoded pictures rather than a constant first frame.
        let numbered = try Self.fixture("numbered-h264-empty-stretches", "mp4")
        let dav = FakeWebDAVServer()
        dav.addFolder("Movies")
        dav.addFile("Movies/Numbered.mp4", contents: numbered)
        let data = WebDAVServerData(address: dav.address, username: dav.username, folders: ["Movies"])
        let davWorld = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")])
        let folder = await davWorld.openFileFolder(AppWorld.webDAVRef(data), share: "Movies")
        try await davWorld.until { !folder.isLoading }
        folder.play(try #require(folder.media.first))
        let davPlayer = try await davWorld.openPlayer()
        try await davWorld.streamPlays(at: .zero, of: .seconds(12))
        let davControls = davWorld.touchControls(for: davPlayer)

        davControls.scrubDragged(to: 2.0 / 12.0)
        try await davWorld.until { davPlayer.scrubPreview?.image != nil }
        let earlyImage = try #require(davPlayer.scrubPreview?.image)

        davControls.scrubDragged(to: 10.0 / 12.0)
        try await davWorld.until { davPlayer.scrubPreview?.image != nil && davPlayer.scrubPreview?.image !== earlyImage }
        let lateImage = try #require(davPlayer.scrubPreview?.image)

        #expect(try Self.pixelSignature(of: earlyImage) != Self.pixelSignature(of: lateImage))
        await davWorld.closePlayer()
    }

    @Test("When I drag the scrub bar on a direct-play MP4 from an SMB or WebDAV share, the preview shows the decoded keyframe near the target time")
    func fileShareDirectPlayMP4DragShowsDecodedKeyframe() async throws {
        let film = try Self.fixture("chapter-list", "mp4")
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(named: "Heat.mp4", contents: film)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .zero, of: .seconds(3))
        let controls = world.touchControls(for: player)

        controls.scrubDragged(to: 0.5)
        try await world.until { player.scrubPreview?.image != nil }
        let preview = try #require(player.scrubPreview)
        #expect(preview.aspectRatio > 0)
        #expect((preview.image?.width ?? 0) > 0 && (preview.image?.height ?? 0) > 0)
        await world.closePlayer()
    }

    @Test("Scrubbing within the same keyframe interval or returning to a previously scrubbed spot on a file share shows the cached frame without reading the share again")
    func fileShareCachesDecodedFrames() async throws {
        let film = try Self.fixture("numbered-h264-empty-stretches", "mp4")
        let dav = FakeWebDAVServer()
        dav.addFolder("Movies")
        dav.addFile("Movies/Heat.mp4", contents: film)
        let data = WebDAVServerData(address: dav.address, username: dav.username, folders: ["Movies"])
        let world = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")])
        let folder = await world.openFileFolder(AppWorld.webDAVRef(data), share: "Movies")
        try await world.until { !folder.isLoading }
        folder.play(try #require(folder.media.first))
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .zero, of: .seconds(12))
        let controls = world.touchControls(for: player)

        // First scrub to 2 s (keyframe at 2 s).
        controls.scrubDragged(to: 2.0 / 12.0)
        try await world.until { player.scrubPreview?.image != nil }
        let frameAt2 = try #require(player.scrubPreview?.image)

        // Scrub to 8 s (keyframe at 8 s).
        controls.scrubDragged(to: 8.0 / 12.0)
        try await world.until { player.scrubPreview?.image != nil && player.scrubPreview?.image !== frameAt2 }
        let frameAt8 = try #require(player.scrubPreview?.image)

        let readsBeforeCacheHit = dav.readCount
        // Within same GOP as 8 s (8.5 s) -> instant cache hit, zero reads.
        controls.scrubDragged(to: 8.5 / 12.0)
        #expect(player.scrubPreview?.image === frameAt8)
        // Return to 2 s -> instant cache hit, zero reads.
        controls.scrubDragged(to: 2.0 / 12.0)
        #expect(player.scrubPreview?.image === frameAt2)
        #expect(dav.readCount == readsBeforeCacheHit)
        await world.closePlayer()
    }

    @Test("When a scrub on a file share lands in an empty stretch with no pictures, playback continues undisturbed and the preview keeps its last shown frame")
    func emptyStretchKeepsLastFrame() async throws {
        let film = try Self.fixture("numbered-h264-empty-stretches", "mp4")
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(named: "Heat.mp4", contents: film)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .zero, of: .seconds(12))
        let controls = world.touchControls(for: player)

        // 2 s has a real picture.
        controls.scrubDragged(to: 2.0 / 12.0)
        try await world.until { player.scrubPreview?.image != nil }
        let first = try #require(player.scrubPreview?.image)
        var blanks = 0
        let watch = Task {
            for await isBlank in Observations({ player.scrubPreview?.image == nil }) where isBlank { blanks += 1 }
        }

        // 6 s sits inside the empty stretch (5 s to 7 s), so its attempt yields no picture. One
        // attempt runs at a time, so the frame at 4 s says it has ended.
        controls.scrubDragged(to: 6.0 / 12.0)
        for _ in 0..<20 { await Task.yield() }
        controls.scrubDragged(to: 4.0 / 12.0)
        try await world.until { player.scrubPreview?.image !== first }

        #expect(blanks == 0)
        watch.cancel()
        #expect(player.phase == .playing)
        await world.closePlayer()
    }

    // MARK: - Interaction, lifecycle, and placeholder rules

    @Test("While the first preview frame is still loading on an item that supports previews, the model exposes a preview placeholder with the video's aspect ratio and no image")
    func placeholderShowsBeforeFirstFrame() async throws {
        let tile0 = try Self.spriteSheet(cellWidth: 320, cellHeight: 180, tileWidth: 1, tileHeight: 1, colors: [Self.red])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 320, height: 180, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 1, intervalMilliseconds: 10_000, tiles: [0: tile0]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(60))

        den.holdResponses(to: .trickplay)
        controls.scrubDragged(to: 0.1)
        try await world.until { den.heldResponseCount == 1 }

        let placeholder = try #require(player.scrubPreview)
        #expect(placeholder.image == nil)
        #expect(abs(placeholder.aspectRatio - 320.0 / 180.0) < 0.01)

        den.releaseResponses()
        try await world.until { player.scrubPreview?.image != nil }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.red)
        await world.closePlayer()
    }

    @Test("While the first preview frame of a share film whose pixels are not square is still loading, the placeholder has the shape the film is shown at")
    func shareFilmPlaceholderHasItsShape() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(named: "Heat.mkv", contents: try Self.fixture("anamorphic", "mkv"))
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .zero, of: .seconds(2))
        let controls = world.touchControls(for: player)

        controls.scrubDragged(to: 0.5)

        let placeholder = try #require(player.scrubPreview)
        #expect(placeholder.image == nil)
        #expect(abs(placeholder.aspectRatio - 64.0 / 27) < 0.0001)
        await world.closePlayer()
    }

    @Test("While dragging rapidly across positions, at most one fetch or decode runs at a time, intermediate targets are skipped, and a stale response never overwrites a newer position")
    func rapidDragCoalescesLatestWins() async throws {
        let tile0 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.red])
        let tile1 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.green])
        let tile2 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.blue])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 3, intervalMilliseconds: 10_000, tiles: [0: tile0, 1: tile1, 2: tile2]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(30))

        den.holdResponses(to: .trickplay)
        // Start on tile 0 -> held.
        controls.scrubDragged(to: 1.0 / 30.0)
        try await world.until { den.heldResponseCount == 1 }

        // Rapidly drag across tile 1 (intermediate) to tile 2 (final) while tile 0 is still held.
        // Yield between ticks so a broken non-single-flight loader would actually launch tile 1.
        controls.scrubDragged(to: 15.0 / 30.0)
        try await Task.sleep(for: .milliseconds(20))
        #expect(den.heldResponseCount == 1)
        controls.scrubDragged(to: 25.0 / 30.0)
        try await Task.sleep(for: .milliseconds(20))
        // Only tile 0 is in flight so far (single-flight).
        #expect(den.heldResponseCount == 1)

        // Release tile 0, keep holding subsequent requests -> tile 0 paints progressively (red)
        // so the card doesn't stay black during a fast drag, while the loop skips tile 1 and
        // immediately fetches tile 2.
        den.answerHeldResponses()
        try await world.until { den.heldResponseCount == 1 }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.red)
        let progressiveImage = player.scrubPreview?.image

        den.releaseResponses()
        try await world.until { player.scrubPreview?.image != nil && player.scrubPreview?.image !== progressiveImage }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)
        let paths = Self.trickplayRequests(on: den).map(\.path)
        #expect(paths.contains { $0.hasSuffix("/0.jpg") })
        #expect(!paths.contains { $0.hasSuffix("/1.jpg") })
        #expect(paths.contains { $0.hasSuffix("/2.jpg") })

        // Now prove a slow uncached tile (tile 1, green) can NEVER overwrite a newer already-
        // displayed cached tile (tile 2, blue).
        den.holdResponses(to: .trickplay)
        controls.scrubDragged(to: 15.0 / 30.0)
        try await world.until { den.heldResponseCount == 1 }
        // Drag onto cached tile 2 -> publishes blue synchronously with a newer seq.
        controls.scrubDragged(to: 25.0 / 30.0)
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)
        // Releasing tile 1 must NOT clobber blue with stale green.
        den.releaseResponses()
        try await Task.sleep(for: .milliseconds(30))
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)
        await world.closePlayer()
    }

    @Test("When a drag-scrub ends, the preview clears immediately and any in-flight preview fetch or decode is cancelled")
    func endingScrubClearsPreviewAndCancelsWork() async throws {
        let tile0 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.red])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 1, intervalMilliseconds: 10_000, tiles: [0: tile0]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(60))

        den.holdResponses(to: .trickplay)
        controls.scrubDragged(to: 0.25)
        try await world.until { den.heldResponseCount == 1 }
        #expect(player.scrubPreview != nil)

        controls.scrubEnded(at: 0.25)
        #expect(player.scrubPreview == nil)
        try await world.until { den.cancelledHeldResponseCount == 1 }

        den.releaseResponses()
        #expect(player.scrubPreview == nil)
        await world.closePlayer()
    }

    @Test("Ending a scrub while a preview request is in flight and immediately re-scrubbing preserves single-flight and cancels the superseded work")
    func liftAndRescrubDuringHeldFetchKeepsSingleFlight() async throws {
        let tile0 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.red])
        let tile1 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.green])
        let tile2 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.blue])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 3, intervalMilliseconds: 10_000, tiles: [0: tile0, 1: tile1, 2: tile2]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(30))

        den.holdResponses(to: .trickplay)
        // First scrub starts tile 0 and parks on the server.
        controls.scrubDragged(to: 1.0 / 30.0)
        try await world.until { den.heldResponseCount == 1 }

        // Cancel the active scrub while tile 0 is still held, then immediately re-scrub to tile 1
        // before the old worker finishes unwinding. `heldResponseCount` keeps the cancelled slot
        // until drained, so tile 1 brings it to 2 while `cancelledHeldResponseCount` hits 1.
        player.cancelPreview()
        #expect(player.scrubPreview == nil)
        controls.scrubDragged(to: 15.0 / 30.0)
        try await world.until { den.cancelledHeldResponseCount == 1 && den.heldResponseCount == 2 }

        // Even after the old cancelled worker finishes unwinding, dragging onto tile 2 must NOT
        // launch a second concurrent worker while tile 1 is still held.
        try await Task.sleep(for: .milliseconds(20))
        controls.scrubDragged(to: 25.0 / 30.0)
        try await Task.sleep(for: .milliseconds(20))
        #expect(den.heldResponseCount == 2)

        // Answering the parked slots drains tile 1 (paints green progressively) and advances the
        // single worker cleanly to tile 2.
        den.answerHeldResponses()
        try await world.until { den.heldResponseCount == 1 }
        let greenImage = try #require(player.scrubPreview?.image)
        try Self.expectColor(greenImage, closeTo: Self.green)

        den.releaseResponses()
        try await world.until { player.scrubPreview?.image != nil && player.scrubPreview?.image !== greenImage }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)

        // Ending the second scrub clears immediately.
        controls.scrubEnded(at: 25.0 / 30.0)
        #expect(player.scrubPreview == nil)
        await world.closePlayer()
    }

    @Test("After playback settles, background warm-up caches the current position so the first scrub shows an image immediately instead of a black placeholder")
    func backgroundWarmupSeedsFirstScrubWithoutBlackFlash() async throws {
        // Nothing the app shows says when the warm-up is done, and the first picture a simulator
        // decodes takes it seconds. A scrub ends the warm-up, so each longer wait is a new player's.
        var wait = Duration.milliseconds(30)
        while try await !firstScrubIsSeeded(afterWarmingFor: wait) {
            try #require(wait < .seconds(10), "the first scrub showed no image")
            wait *= 2
        }
    }

    /// Whether a scrub `wait` after the warm-up's fetch opens on the picture playback is at. When it
    /// does, the scrubbed picture then replaces it.
    private func firstScrubIsSeeded(afterWarmingFor wait: Duration) async throws -> Bool {
        let tile0 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.red])
        let tile1 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.green])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 2, intervalMilliseconds: 10_000, tiles: [0: tile0, 1: tile1]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, duration: .seconds(20))

        // Before the warm-up settle delay, zero trickplay requests are made.
        #expect(Self.trickplayRequests(on: den).isEmpty)

        // Once the settle delay elapses, background warm-up fetches tile 0 for the current position (5 s).
        try await world.clock.waitForSleep(dueIn: .milliseconds(1500))
        world.clock.advance(by: .milliseconds(1500))
        try await world.until { Self.trickplayRequests(on: den).count == 1 }
        try await Task.sleep(for: wait)

        // Now scrub directly to an uncached tile (tile 1, held on the server): frame 1 immediately
        // seeds with the warmed current-position frame (red) instead of an empty black card.
        den.holdResponses(to: .trickplay)
        controls.scrubDragged(to: 15.0 / 20.0)
        guard let seedImage = player.scrubPreview?.image else {
            den.releaseResponses()
            await world.closePlayer()
            return false
        }
        try Self.expectColor(seedImage, closeTo: Self.red)
        try await world.until { den.heldResponseCount == 1 }

        // Releasing tile 1 replaces the seed with the target frame (green).
        den.releaseResponses()
        try await world.until { player.scrubPreview?.image != nil && player.scrubPreview?.image !== seedImage }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.green)
        await world.closePlayer()
        return true
    }

    @Test("Continuous scrub on Apple TV — both floor swipe and full-HUD scrubber swipe — shows the preview card and timestamp bubble together, and hides both when the swipe commits or cancels")
    func tvContinuousScrubShowsAndHidesPreview() async throws {
        let tile0 = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.red, Self.green, Self.blue, Self.yellow]
        )
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 4, intervalMilliseconds: 10_000, tiles: [0: tile0]),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        let controls = world.remoteControls(for: player)
        try await world.streamPlays(at: .seconds(5), of: .seconds(40))
        try await world.until { controls.state == .floor }

        // 1. Floor swipe: enters swipeScrub(chrome: false), shows linked bubble + preview, Back cancels both.
        controls.pan(.swipeHorizontal(deltaProgress: 0.5))
        #expect(controls.state == .swipeScrub(chrome: false))
        #expect(controls.showsFloorScrubBar)
        #expect(controls.showsFloorScrubBubble)
        try await world.until { player.scrubPreview?.image != nil }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)

        controls.send(.menu)
        #expect(controls.state == .floor)
        #expect(!controls.showsFloorScrubBubble)
        #expect(player.scrubPreview == nil)

        // 2. Floor swipe committed via Select: bubble + preview clear together immediately while the
        // floor bar finishes its landing glide.
        controls.pan(.swipeHorizontal(deltaProgress: 0.5))
        #expect(controls.showsFloorScrubBubble)
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)

        controls.send(.select)
        #expect(controls.state == .floor)
        #expect(!controls.showsFloorScrubBubble)
        #expect(player.scrubPreview == nil)
        try await world.until { world.engine.calls.contains("seek(25.0)") }
        try await world.streamPlays(at: .seconds(25), of: .seconds(40))

        // 3. Full-HUD scrubber swipe: shows bubble and preview card, Select commits and hides both.
        controls.send(.click(.up))
        #expect(controls.state == .fullHUD)
        #expect(!controls.showsHUDScrubBubble)
        controls.scrubberFocusChanged(true)
        controls.pan(.swipeHorizontal(deltaProgress: -0.5))
        #expect(controls.state == .swipeScrub(chrome: true))
        #expect(controls.showsHUDScrubBubble)
        // Frame 1 seeds with the cached playback position (25 s, blue) while cell 0 (red) extracts.
        let hudSeed = player.scrubPreview?.image
        try await world.until { player.scrubPreview?.image != nil && player.scrubPreview?.image !== hudSeed }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.red)

        controls.send(.select)
        #expect(controls.state == .fullHUD)
        #expect(!controls.showsHUDScrubBubble)
        #expect(player.scrubPreview == nil)
        await world.closePlayer()
    }

    @Test("Apple TV ±10 s click-seek — both on the floor and on the full-HUD scrubber — shows the linked preview card (with placeholder) and timestamp bubble, then hides both together when the seek commits")
    func tvFloorClickSeekShowsLinkedBubbleAndClearsOnCommit() async throws {
        let tile0 = try Self.spriteSheet(
            cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
            colors: [Self.red, Self.green, Self.blue, Self.yellow]
        )
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 4, intervalMilliseconds: 10_000, tiles: [0: tile0]),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        let controls = world.remoteControls(for: player)
        try await world.streamPlays(at: .seconds(5), of: .seconds(40))
        try await world.until { controls.state == .floor }

        // 1. Floor ±10 s click-seek: placeholder immediately, then green, then both clear on commit.
        den.holdResponses(to: .trickplay)
        controls.send(.click(.right))
        #expect(controls.state == .clickSeek)
        #expect(controls.showsFloorScrubBar)
        #expect(controls.showsFloorScrubBubble)
        #expect(player.scrubPreview != nil && player.scrubPreview?.image == nil)
        try await world.until { den.heldResponseCount == 1 }

        den.releaseResponses()
        try await world.until { player.scrubPreview?.image != nil }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.green)

        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { !controls.showsFloorScrubBubble }
        #expect(player.scrubPreview == nil)
        try await world.until { world.engine.calls.contains("seek(15.0)") }
        try await world.streamPlays(at: .seconds(15), of: .seconds(40))

        // 2. Full-HUD focused-scrubber ±10 s click step: shows linked HUD bubble + preview (25 s -> blue),
        // then clears both together when the debounced seek commits.
        controls.send(.click(.up))
        #expect(controls.state == .fullHUD)
        #expect(!controls.showsHUDScrubBubble)
        controls.scrubberFocusChanged(true)
        controls.step(.right)
        #expect(controls.state == .fullHUD)
        #expect(controls.showsHUDScrubBubble)
        let seed = player.scrubPreview?.image
        try await world.until { player.scrubPreview?.image != nil && player.scrubPreview?.image !== seed }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.blue)

        try await world.clock.waitForSleep(dueIn: SeekCommitCoalescer.interval)
        world.clock.advance(by: SeekCommitCoalescer.interval)
        try await world.until { !controls.showsHUDScrubBubble }
        #expect(player.scrubPreview == nil)
        try await world.until { world.engine.calls.contains("seek(25.0)") }
        await world.closePlayer()
    }

    @Test("Touch double-tap and VoiceOver ±10 s steps never show the preview card and make zero preview requests")
    func discreteStepsNeverShowPreview() async throws {
        let tile0 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 2, tileHeight: 2,
                                         colors: [Self.red, Self.green, Self.blue, Self.yellow])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 2, tileHeight: 2,
                      thumbnailCount: 4, intervalMilliseconds: 10_000, tiles: [0: tile0]),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        let touch = world.touchControls(for: player)
        try await world.streamPlays(at: .seconds(5), of: .seconds(40))

        // iOS double-tap ±10 s.
        touch.tap(at: Self.rightThird, in: Self.surface)
        touch.tap(at: Self.rightThird, in: Self.surface)
        #expect(player.scrubPreview == nil)

        // iOS VoiceOver adjust ±10 s.
        touch.adjustScrubBar(.forward)
        #expect(player.scrubPreview == nil)

        for _ in 0..<10 { await Task.yield() }
        #expect(Self.trickplayRequests(on: den).isEmpty)
        await world.closePlayer()
    }

    @Test("Advancing to the next or previous episode, or starting another file, clears cached preview frames so the previous item's image never appears on the new item")
    func switchingItemClearsPreviousPreviews() async throws {
        let ep1Tile = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.red])
        let ep2Tile = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.cyan])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [2])
            .trickplay(of: "Severance S1E1", [
                .init(width: 160, height: 90, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 1, intervalMilliseconds: 10_000, tiles: [0: ep1Tile]),
            ])
            .trickplay(of: "Severance S1E2", [
                .init(width: 160, height: 90, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 1, intervalMilliseconds: 10_000, tiles: [0: ep2Tile]),
            ])
        let (world, player, controls) = try await openJellyfinMovie(den, title: "Severance S1E1", duration: .seconds(60))
        try await world.until { player.nextEpisode != nil }

        // Scrub on episode 1 to populate its cache.
        controls.scrubDragged(to: 0.1)
        try await world.until { player.scrubPreview?.image != nil }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.red)
        controls.scrubEnded(at: 0.1)

        // Advance to episode 2 while holding tile responses.
        den.holdResponses(to: .trickplay)
        await player.playNext()
        try await world.streamPlays(at: .zero, of: .seconds(60))

        controls.scrubDragged(to: 0.1)
        try await world.until { den.heldResponseCount == 1 }
        // Must show placeholder, NEVER episode 1's red frame.
        #expect(player.scrubPreview?.image == nil)

        den.releaseResponses()
        try await world.until { player.scrubPreview?.image != nil }
        try Self.expectColor(try #require(player.scrubPreview?.image), closeTo: Self.cyan)
        await world.closePlayer()
    }

    @Test("A file with unknown duration stays non-scrubbable and makes no preview request")
    func unknownDurationMakesNoPreviewRequest() async throws {
        let tile0 = try Self.spriteSheet(cellWidth: 160, cellHeight: 90, tileWidth: 1, tileHeight: 1, colors: [Self.red])
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 1)
            .trickplay(of: "Heat", [
                .init(width: 160, height: 90, tileWidth: 1, tileHeight: 1,
                      thumbnailCount: 1, intervalMilliseconds: 10_000, tiles: [0: tile0]),
            ])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Heat", on: den)
        let player = try await world.openPlayer()
        world.engine.push(.playing(5, duration: .indefinite))
        try await world.engine.settle()
        let controls = world.touchControls(for: player)

        #expect(!player.hasKnownDuration)
        controls.scrubDragged(to: 0.5)
        player.beginPreview(at: CMTime(seconds: 10, preferredTimescale: 600), continuous: true)
        for _ in 0..<10 { await Task.yield() }
        #expect(player.scrubPreview == nil)
        #expect(Self.trickplayRequests(on: den).isEmpty)
        await world.closePlayer()
    }
}
