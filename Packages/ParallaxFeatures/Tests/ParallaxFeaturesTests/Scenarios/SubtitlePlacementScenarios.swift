import CoreGraphics
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxSubtitles
import Testing

/// Where a picked subtitle is drawn on the screen, for a widescreen film from a Jellyfin server,
/// which reports the picture's size as 1920×1080, and for one off an SMB share, whose own headers
/// give it. The window is a portrait iPad's, so the film is letterboxed in it.
@MainActor
@Suite("Where a subtitle is drawn", .timeLimit(.minutes(1)))
struct SubtitlePlacementScenarios {
    private static let window = CGSize(width: 768, height: 1024)
    private static let raised = SubtitleStyle.standard.with { $0.verticalOffsetRatio = 0.12 }
    private static let srt = "1\n00:00:01,000 --> 00:00:04,000\nThe heat is on.\n"
    private static let ass = "[Script Info]\nScriptType: v4.00+\n\n[Events]\n"
        + "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
        + "Dialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,The heat is on.\n"

    private func pickTheServersSubtitle(
        _ content: FakeJellyfinServer.SubtitleTrack.Content,
        on picture: (width: Int, height: Int, aspectRatio: String, isAnamorphic: Bool) = (1920, 1080, "16:9", false)
    ) async throws -> (AppWorld, PlayerViewModel) {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .streams("Heat", subtitles: [FakeJellyfinServer.SubtitleTrack(language: "eng", title: "English", content)])
            .picture(of: "Heat", width: picture.width, height: picture.height,
                     aspectRatio: picture.aspectRatio, isAnamorphic: picture.isAnamorphic)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: try await world.session(on: den))
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(170 * 60))
        await player.selectSubtitleTrack(try #require(player.availableSubtitleTracks.first))
        try await world.until { player.subtitleRenderer != nil }
        return (world, player)
    }

    @Test("an ASS subtitle from the server draws on the film's picture, at the film's own size, and my lift leaves it where its author put it")
    func authoredDrawsOnThePicture() async throws {
        let (world, player) = try await pickTheServersSubtitle(.ass(Self.ass))

        let placement = player.subtitlePlacement(on: Self.window, style: Self.raised)

        #expect(placement.canvas == SubtitleDriver.Canvas(
            rect: CGRect(x: 0, y: 296, width: 768, height: 432), storage: CGSize(width: 1920, height: 1080)))
        #expect(placement.lift == 0)
        await world.closePlayer()
    }

    @Test("an ASS subtitle from the server draws on the picture as it is shown: a widescreen DVD's at 16:9, and a scope film's at its exact shape, which the server rounds",
          arguments: [
            (width: 720, height: 480, aspectRatio: "16:9", isAnamorphic: true, top: 296.0, tall: 432.0),
            (width: 1920, height: 816, aspectRatio: "2.35:1", isAnamorphic: false, top: 348.8, tall: 326.4),
          ])
    func authoredDrawsOnTheShownPicture(
        width: Int, height: Int, aspectRatio: String, isAnamorphic: Bool, top: Double, tall: Double
    ) async throws {
        let (world, player) = try await pickTheServersSubtitle(.ass(Self.ass), on: (width, height, aspectRatio, isAnamorphic))

        let canvas = player.subtitlePlacement(on: Self.window, style: Self.raised).canvas

        #expect(abs(canvas.rect.minX) < 0.01 && abs(canvas.rect.width - Self.window.width) < 0.01, "\(canvas.rect)")
        #expect(abs(canvas.rect.minY - top) < 0.01 && abs(canvas.rect.height - tall) < 0.01, "\(canvas.rect)")
        #expect(canvas.storage == CGSize(width: width, height: height))
        await world.closePlayer()
    }

    @Test("an ASS subtitle from a server that reports the film's size as zero draws across the whole window")
    func authoredOnAZeroSizedFilmDrawsOnTheWindow() async throws {
        let (world, player) = try await pickTheServersSubtitle(.ass(Self.ass), on: (0, 0, "", false))

        let canvas = player.subtitlePlacement(on: Self.window, style: Self.raised).canvas

        #expect(canvas == SubtitleDriver.Canvas(rect: CGRect(origin: .zero, size: Self.window), storage: nil))
        await world.closePlayer()
    }

    @Test("an SRT subtitle from the server draws across the whole window, letterbox bands included, and rises by my lift")
    func convertedDrawsOnTheWindow() async throws {
        let (world, player) = try await pickTheServersSubtitle(.srt(Self.srt))

        let placement = player.subtitlePlacement(on: Self.window, style: Self.raised)

        #expect(placement.canvas == SubtitleDriver.Canvas(rect: CGRect(origin: .zero, size: Self.window), storage: nil))
        #expect(placement.lift == 0.12 * 1024)
        await world.closePlayer()
    }

    @Test("an ASS subtitle beside an SMB film draws on the film's picture as it is shown, at the size the film is stored at, and my lift leaves it where its author put it",
          arguments: [
            ("numbered-h264", "mp4", CGRect(x: 0, y: 296, width: 768, height: 432)),
            // Stored at the same size, with pixels a third wider than they are tall.
            ("anamorphic", "mkv", CGRect(x: 0, y: 350, width: 768, height: 324)),
          ])
    func authoredOnAShareFilmDrawsOnThePicture(name: String, type: String, picture: CGRect) async throws {
        let film = try Data(contentsOf: try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: type)))
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(named: "Heat.\(type)", contents: film, beside: ["Heat.en.ass": Data(Self.ass.utf8)])
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(10))
        await player.selectSubtitleTrack(try #require(player.availableSubtitleTracks.first))
        try await world.until { player.subtitleRenderer != nil }

        let placement = player.subtitlePlacement(on: Self.window, style: Self.raised)

        let rect = placement.canvas.rect
        #expect(abs(rect.minX - picture.minX) < 0.01 && abs(rect.minY - picture.minY) < 0.01, "\(rect)")
        #expect(abs(rect.width - picture.width) < 0.01 && abs(rect.height - picture.height) < 0.01, "\(rect)")
        #expect(placement.canvas.storage == CGSize(width: 160, height: 90))
        #expect(placement.lift == 0)
        await world.closePlayer()
    }

    @Test("an ASS subtitle beside an SMB film whose headers give no picture size draws across the whole window, and my lift leaves it where its author put it")
    func authoredOnAnUnsizedFilmDrawsOnTheWindow() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(beside: ["Heat.en.ass": Data(Self.ass.utf8)])
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(1), of: .seconds(170 * 60))
        await player.selectSubtitleTrack(try #require(player.availableSubtitleTracks.first))
        try await world.until { player.subtitleRenderer != nil }
        #expect(player.sidecarSubtitleInfo?.format == .ass)

        let placement = player.subtitlePlacement(on: Self.window, style: Self.raised)

        #expect(placement.canvas == SubtitleDriver.Canvas(rect: CGRect(origin: .zero, size: Self.window), storage: nil))
        #expect(placement.lift == 0)
    }

    @Test("the overlay draws an SRT subtitle's line across the whole window in my color at the engine's time, and draws nothing once subtitles are off")
    func theOverlayDrawsTheLineInMyColor() async throws {
        let (world, player) = try await pickTheServersSubtitle(.srt("1\n00:00:00,000 --> 00:00:04,000\nThe heat is on.\n"))
        let red = SubtitleStyle.standard.with { $0.foreground = SubtitleStyle.RGBA(red: 1, green: 0, blue: 0) }
        let tuning = SubtitleCueTuning(pointSize: 40, bottom: 48, insetX: 32)
        let driver = SubtitleDriver()
        let feed = player.subtitleFeed

        player.applySubtitleAppearance(red, on: Self.window, tuning: tuning)
        world.mount {
            await driver.run(feed, scale: 1) {
                player.subtitlePlacement(on: Self.window, style: red).canvas
            } onCanvasPushed: {
                player.applySubtitleAppearance(red, on: Self.window, tuning: tuning)
            }
        }

        try await world.until { driver.shownFrame?.image != nil }
        let frame = try #require(driver.shownFrame)
        #expect(frame.canvasSize == Self.window)
        let ink = try Self.opaqueColors(of: try #require(frame.image))
        #expect(ink.contains { $0.red > 200 && $0.green < 60 && $0.blue < 60 })
        #expect(!ink.contains { $0.red > 200 && $0.green > 200 && $0.blue > 200 })

        await player.selectSubtitleTrack(nil)
        try await world.clock.waitForSleep(dueIn: Self.overlayTick)
        world.clock.advance(by: Self.overlayTick)
        try await world.until { driver.shownFrame == nil }
    }

    /// How often the overlay reads the engine's clock.
    private static let overlayTick = Duration.milliseconds(66)

    private static func opaqueColors(of image: CGImage) throws -> [(red: UInt8, green: UInt8, blue: UInt8)] {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let count = image.width * image.height * 4
        let data = try #require(context.data)
        let bytes = Array(UnsafeBufferPointer(start: data.bindMemory(to: UInt8.self, capacity: count), count: count))
        return stride(from: 0, to: count, by: 4)
            .filter { bytes[$0 + 3] > 200 }
            .map { (bytes[$0], bytes[$0 + 1], bytes[$0 + 2]) }
    }
}
