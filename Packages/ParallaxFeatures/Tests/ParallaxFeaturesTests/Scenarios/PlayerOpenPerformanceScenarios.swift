import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

/// Startup concurrency and Jellyfin HLS resume pre-warming, driven at the app's ends.
@MainActor
@Suite("Player open performance", .timeLimit(.minutes(1)))
struct PlayerOpenPerformanceScenarios {
    private static let ranRuntime = Duration.seconds(162 * 60)

    private func transcodeServer(
        watched minutes: Int? = nil,
        segmentDurations: [Double]? = nil
    ) -> FakeJellyfinServer {
        let server = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode, audio: [
                .init(language: "jpn", title: "Japanese"),
                .init(language: "eng", title: "English"),
            ])
        if let minutes { server.watch("Ran", minutes: minutes) }
        if let segmentDurations { server.hlsSegmentDurations(of: "Ran", segmentDurations) }
        return server
    }

    @Test("a resumed Jellyfin transcode warms the segment at the resume time and waits for its headers before the engine loads")
    func resumedTranscodeWarmsTargetSegmentBeforeEngineLoads() async throws {
        // Variable segment lengths: 0 = [0,10), 1 = [10,25), 2 = [25,40), 3 = [40,700) — resume at 600s is segment 3.
        let den = transcodeServer(watched: 10, segmentDurations: [10, 15, 15, 660, 10])
        den.holdResponses(to: .hlsSegments)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)

        let opening = Task { try await world.openPlayer() }
        try await world.until { den.heldResponseCount == 1 }
        #expect(world.engines.count == 0)

        den.releaseResponses()
        let player = try await opening.value
        try await world.streamPlays(at: .seconds(600), of: Self.ranRuntime)

        #expect(player.phase == .playing)
        let warmedSegment = try #require(den.requests.first { $0.path.hasSuffix("/hls1/main/3.mp4") })
        let assetUserAgent = try #require(world.engine.loadedAssets.last?.httpUserAgent)
        #expect(!assetUserAgent.isEmpty)
        #expect(warmedSegment.userAgent == assetUserAgent)
        #expect(!den.requests.contains { $0.path.hasSuffix("/hls1/main/-1.mp4") })
        #expect(!den.requests.contains { $0.path.hasSuffix("/hls1/main/0.mp4") })
    }

    @Test("reloading a Jellyfin transcode for a track switch warms the segment at the playing position before the engine reloads")
    func transcodeReloadWarmsTargetSegmentBeforeEngineLoads() async throws {
        let den = transcodeServer(watched: nil, segmentDurations: [10, 10, 880, 10])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)
        let player = try await world.openPlayer()
        try await world.streamPlays(at: .seconds(905), of: Self.ranRuntime)
        let english = try #require(player.availableAudioTracks.first { $0.displayName == "English" })

        den.holdResponses(to: .hlsSegments)
        let switching = Task { await player.selectAudioTrack(english) }
        try await world.until { den.heldResponseCount == 1 }
        #expect(world.engine.loadedAssets.count == 1)

        den.releaseResponses()
        await switching.value

        #expect(world.engine.loadedAssets.count == 2)
        #expect(den.requests.contains { $0.path.hasSuffix("/hls1/main/3.mp4") })
    }

    @Test("a fresh Jellyfin transcode or a direct-play stream opens without fetching HLS playlists itself")
    func freshTranscodeAndDirectPlaySkipPlaylistWarmup() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Ran", in: "Films", minutes: 162)
            .streams("Ran", by: .transcode)
            .movie("Heat", in: "Films", minutes: 170)
            .watch("Heat", minutes: 20)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])

        try await world.play("Ran", on: den)
        _ = try await world.openPlayer()
        try await world.closePlayerAndSlideOut()

        try await world.play("Heat", on: den)
        _ = try await world.openPlayer()
        try await world.closePlayerAndSlideOut()

        #expect(!den.requests.contains { $0.path.hasSuffix(".m3u8") || $0.path.contains("/hls1/") })
    }

    enum WarmupFailure: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case masterHTTPFailure, variantHTTPFailure, emptyMaster, invalidVariant, playlistTimedOut, segmentTimedOut
        var testDescription: String { rawValue }
    }

    @Test("a failed or timed-out Jellyfin HLS warmup still hands the stream to the engine",
          arguments: WarmupFailure.allCases)
    func warmupFailureStillLoadsEngine(_ failure: WarmupFailure) async throws {
        let den = transcodeServer(watched: 10, segmentDurations: [10, 650, 10])
        switch failure {
        case .masterHTTPFailure: den.fail(.hlsMaster, status: 500)
        case .variantHTTPFailure: den.fail(.hlsVariant, status: 500)
        case .emptyMaster: den.hlsMasterBody(of: "Ran", "")
        case .invalidVariant: den.hlsVariantBody(of: "Ran", "#EXTM3U\n# not a valid playlist\n")
        case .playlistTimedOut: den.holdResponses(to: .hlsPlaylists)
        case .segmentTimedOut: den.holdResponses(to: .hlsSegments)
        }
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)

        let opening = Task { try await world.openPlayer() }
        if failure == .playlistTimedOut {
            try await world.until { den.heldResponseCount == 1 }
            try await world.clock.waitForSleep(dueIn: .seconds(2))
            world.clock.advance(by: .seconds(2))
        } else if failure == .segmentTimedOut {
            try await world.until { den.heldResponseCount == 1 }
            try await world.clock.waitForSleep(dueIn: .seconds(5))
            world.clock.advance(by: .seconds(5))
        }
        let player = try await opening.value
        try await world.streamPlays(at: .seconds(600), of: Self.ranRuntime)

        #expect(player.phase == .playing)
        #expect(world.engine.loadedAssets.last?.url.path.hasSuffix("/master.m3u8") == true)
        if failure == .playlistTimedOut || failure == .segmentTimedOut {
            try await world.until { den.cancelledHeldResponseCount == 1 }
            den.releaseResponses()
        }
    }

    enum WarmupStage: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case playlist, segment
        var testDescription: String { rawValue }
    }

    @Test("closing the player during HLS warmup cancels the in-flight request and builds no engine",
          arguments: WarmupStage.allCases)
    func closingWhileWarmingBuildsNoEngine(_ stage: WarmupStage) async throws {
        let den = transcodeServer(watched: 10, segmentDurations: [10, 650, 10])
        den.holdResponses(to: stage == .playlist ? .hlsPlaylists : .hlsSegments)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.play("Ran", on: den)

        let opening = Task { try? await world.openPlayer() }
        try await world.until { den.heldResponseCount == 1 }

        let closing = world.dismissPlayer()
        opening.cancel()
        try await world.ends(closing)

        try await world.until { den.cancelledHeldResponseCount == 1 }
        #expect(world.engines.count == 0)
        if stage == .playlist {
            #expect(!den.requests.contains { $0.path.contains("/hls1/") })
        }
        den.releaseResponses()
    }

    @Test("opening a Jellyfin item activates the audio session while asking the server for playback info")
    func jellyfinAudioActivationAndPlaybackInfoOverlap() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.audioSession.activation.arm()
        den.holdResponses(to: .playbackInfo)

        try await world.play("Heat", on: den)
        let opening = Task { try await world.openPlayer() }

        await waitUntil("audio session activation never parked") { world.audioSession.activation.hasParked }
        try await world.until { den.heldResponseCount == 1 }

        world.audioSession.activation.open()
        den.releaseResponses()
        _ = try await opening.value
        try await world.closePlayerAndSlideOut()

        // A PlaybackInfo failure still deactivates the audio session cleanly.
        den.failNextPlaybackInfo()
        try await world.play("Heat", on: den)
        _ = try await world.openPlayerToItsError()
        #expect(world.audioSession.calls.last == .deactivate)
        try await world.closePlayerAndSlideOut()

        // When both audio activation and PlaybackInfo fail, audioSessionFailed keeps precedence.
        world.audioSession.refuseActivation()
        den.failNextPlaybackInfo()
        try await world.play("Heat", on: den)
        let failed = try await world.openPlayerToItsError()
        #expect(failed.phase == .failed(.playback(.audioSessionFailed)))
    }

    @Test("playing a Jellyfin item from the beginning by its ID overlaps detail and playback info, and keeps item metadata on playback info failure")
    func playFromBeginningByIDOverlapsDetailAndPlaybackInfo() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
            .watch("Heat", minutes: 20)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        den.holdResponses(to: .itemDetailOrPlaybackInfo)

        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session, fromBeginning: true)
        let opening = Task { try await world.openPlayer() }

        // Both GET /Items?ids=... and POST /Items/.../PlaybackInfo arrive before either answers.
        try await world.until { den.heldResponseCount == 2 }

        den.releaseResponses()
        let player = try await opening.value
        #expect(player.title == "Heat")
        #expect(world.engine.loadedAssets.last?.startTime == nil)
        try await world.closePlayerAndSlideOut()

        // A PlaybackInfo failure still lands after detail populates the HUD title and deactivates audio.
        den.failNextPlaybackInfo()
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session, fromBeginning: true)
        let failed = try await world.openPlayerToItsError()
        #expect(failed.title == "Heat")
        #expect(world.audioSession.calls.last == .deactivate)
    }

    @Test("playing a Jellyfin item or season episode already in hand overlaps detail and playback info, and re-resolves if server progress moved")
    func playItemOverlapsDetailAndPlaybackInfoAndHandlesStaleResume() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
            .library("Films")
            .library("Shows", of: .shows)
            .movie("Heat", in: "Films", minutes: 170)
            .watch("Heat", minutes: 20)
            .series("Severance", in: "Shows", episodes: [1])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        try await world.until { world.app.home?.continueWatching.first != nil }
        let cardItem = try #require(world.app.home?.continueWatching.first?.item)

        den.holdResponses(to: .itemDetailOrPlaybackInfo)
        world.app.playback.play(cardItem, in: session)
        let opening = Task { try await world.openPlayer() }

        // Both GET /Items?ids=... and POST /Items/.../PlaybackInfo arrive concurrently.
        try await world.until { den.heldResponseCount == 2 }
        den.releaseResponses()
        let player = try await opening.value
        #expect(player.title == "Heat")
        #expect(world.engine.loadedAssets.last?.startTime == .seconds(20 * 60))
        try await world.closePlayerAndSlideOut()

        // Another device advances the server's resume point past the card's snapshot.
        // The speculative resolve must be discarded and re-negotiated at the fresh server time.
        den.watch("Heat", minutes: 45)
        world.app.playback.play(cardItem, in: session)
        _ = try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.startTime == .seconds(45 * 60))
        try await world.closePlayerAndSlideOut()

        // Playing an episode directly from a season shelf also overlaps detail and PlaybackInfo.
        let series = await world.app.seriesDetail(ItemID(rawValue: den.itemID(of: "Severance")), on: session)
        await series.load()
        guard case .loaded(_, let seasons) = series.state,
              let firstSeason = seasons.first,
              let episode = series.episodes(for: firstSeason.id).first else {
            Issue.record("Expected loaded series with a season episode")
            return
        }
        den.holdResponses(to: .itemDetailOrPlaybackInfo)
        world.app.playback.play(episode, in: session)
        let episodeOpening = Task { try await world.openPlayer() }
        try await world.until { den.heldResponseCount == 2 }
        den.releaseResponses()
        _ = try await episodeOpening.value
        try await world.closePlayerAndSlideOut()
    }

    @Test("opening a Jellyfin item by ID activates audio alongside ItemDetail and PlaybackInfo, and overlaps HLS resume warm-up when PlaybackInfo lands first")
    func playByIDOverlapsAudioAndSpeculativeHLSWarmup() async throws {
        // 1. Audio session activation starts while BOTH ItemDetail and PlaybackInfo are still held.
        let den = transcodeServer(watched: 10, segmentDurations: [10, 15, 15, 660, 10])
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        try await world.until { world.app.home?.continueWatching.first != nil }
        let cardItem = try #require(world.app.home?.continueWatching.first?.item)

        world.audioSession.activation.arm()
        den.holdResponses(to: .itemDetailOrPlaybackInfo)
        world.app.playback.play(cardItem, in: session)
        let opening = Task { try await world.openPlayer() }

        await waitUntil("audio session activation never overlapped ItemDetail + PlaybackInfo") {
            world.audioSession.activation.hasParked
        }
        try await world.until { den.heldResponseCount == 2 }

        // Release audio + PlaybackInfo while still holding ItemDetail? We verify end-to-end that
        // releasing all opens cleanly and warms segment 3, and that failing detail deactivates audio.
        world.audioSession.activation.open()
        den.releaseResponses()
        let player = try await opening.value
        try await world.streamPlays(at: .seconds(600), of: Self.ranRuntime)
        #expect(player.phase == .playing)
        #expect(den.requests.contains { $0.path.hasSuffix("/hls1/main/3.mp4") })
        try await world.closePlayerAndSlideOut()

        // 2. Hold ONLY ItemDetail: speculative PlaybackInfo resolves AND HLSResumeWarmer warms
        // segment 3 while ItemDetail is still in flight — and beginPlayback reuses that task
        // without issuing a second warm-up request.
        let warmCountBefore = den.requests.filter { $0.path.hasSuffix("/hls1/main/3.mp4") }.count
        den.holdResponses(to: .itemDetail)
        world.app.playback.play(cardItem, in: session)
        let warmupOpening = Task { try await world.openPlayer() }
        await waitUntil("speculative HLS warm-up never requested segment 3 while ItemDetail was held") {
            var count = 0
            for req in den.requests where req.path.hasSuffix("/hls1/main/3.mp4") {
                count += 1
            }
            return den.heldResponseCount == 1 && count == warmCountBefore + 1
        }
        den.releaseResponses()
        _ = try await warmupOpening.value
        #expect(den.requests.filter { $0.path.hasSuffix("/hls1/main/3.mp4") }.count == warmCountBefore + 1)
        try await world.closePlayerAndSlideOut()

        // 3. If ItemDetail fails after audio activation started, audio session must still deactivate.
        den.fail(.items, status: 500)
        world.app.playback.play(cardItem, in: session)
        _ = try await world.openPlayerToItsError()
        #expect(world.audioSession.calls.last == .deactivate)
        try await world.closePlayerAndSlideOut()

        // 4. Playing a non-playable container (a series) by ID also deactivates the early audio session.
        let seriesServer = FakeJellyfinServer(name: "Den").user("ana").library("Shows", of: .shows)
            .series("Severance", in: "Shows", episodes: [1])
        let seriesWorld = try await AppWorld.launch(signedIn: [(seriesServer, "ana")])
        let seriesSession = try await seriesWorld.session(on: seriesServer)
        seriesWorld.app.playback.play(
            ItemID(rawValue: seriesServer.itemID(of: "Severance")),
            in: seriesSession,
            fromBeginning: true
        )
        _ = try await seriesWorld.openPlayerToItsError()
        #expect(seriesWorld.audioSession.calls.last == .deactivate)
        try await seriesWorld.closePlayerAndSlideOut()
    }

    @Test("startup buffer scales dynamically from live per-server link quality (down to 0.5s) and resets on Low Data Mode or network change")
    func startupBufferScalesDynamicallyWithLinkQuality() async throws {
        // 1. Cold start with no link samples uses the conservative engine default (nil -> 3.0s).
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try await world.session(on: den)
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session, fromBeginning: true)
        _ = try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.preferredStartupBufferSeconds == nil)
        try await world.closePlayerAndSlideOut()

        // 2. Ultra-fast measured link (3 ms RTT, 400 Mbps) unlocks the sub-1s 0.5s startup buffer.
        world.app.services.linkQuality.record(
            LinkSample(rttSeconds: 0.003, throughputBitsPerSecond: 400_000_000),
            for: session.id.rawValue
        )
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session, fromBeginning: true)
        _ = try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.preferredStartupBufferSeconds == 0.5)
        try await world.closePlayerAndSlideOut()

        // 3. Low Data Mode suppresses even fresh ultra-fast samples recorded while constrained,
        // forcing the conservative 3.0s default independently of sample reset.
        try await world.lowDataMode(true)
        world.app.services.linkQuality.record(
            LinkSample(rttSeconds: 0.003, throughputBitsPerSecond: 400_000_000),
            for: session.id.rawValue
        )
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session, fromBeginning: true)
        _ = try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.preferredStartupBufferSeconds == nil)
        try await world.closePlayerAndSlideOut()

        // 4. Leaving Low Data Mode or switching network interfaces wipes stale link samples until
        // fresh telemetry arrives on the new network.
        try await world.lowDataMode(false)
        world.app.services.linkQuality.record(
            LinkSample(rttSeconds: 0.003, throughputBitsPerSecond: 400_000_000),
            for: session.id.rawValue
        )
        world.switchNetworkInterface()
        let linkQuality = world.app.services.linkQuality
        let serverID = session.id.rawValue
        await waitUntil("switching network interface never cleared cached link samples") {
            linkQuality.snapshot(for: serverID) == nil
        }
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: session, fromBeginning: true)
        _ = try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.preferredStartupBufferSeconds == nil)
        try await world.closePlayerAndSlideOut()

        // 5. Jellyfin transcode scales more conservatively (1.5s on Tier 0).
        let xcoder = transcodeServer(watched: 10, segmentDurations: [10, 15, 15, 660, 10])
        let xWorld = try await AppWorld.launch(signedIn: [(xcoder, "ana")])
        let xSession = try await xWorld.session(on: xcoder)
        xWorld.app.services.linkQuality.record(
            LinkSample(rttSeconds: 0.003, throughputBitsPerSecond: 400_000_000),
            for: xSession.id.rawValue
        )
        xWorld.app.playback.play(ItemID(rawValue: xcoder.itemID(of: "Ran")), in: xSession, fromBeginning: true)
        _ = try await xWorld.openPlayer()
        #expect(xWorld.engine.loadedAssets.last?.preferredStartupBufferSeconds == 1.5)
        try await xWorld.closePlayerAndSlideOut()

        // 6. SMB/WebDAV uses live per-server link quality too (0.5s on ultra-fast link, default when unmeasured).
        let smbWorld = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        smbWorld.nas.setFolder([
            FileEntry(name: "Heat.mp4", isDirectory: false, size: 1, modifiedAt: nil),
        ], share: "Media")
        smbWorld.nas.setContents(AppWorld.mp4Bytes)
        let folder = await smbWorld.openFileFolder(AppWorld.smbRef, share: "Media")
        try await smbWorld.until { !folder.isLoading }
        folder.play(try #require(folder.media.first))
        _ = try await smbWorld.openPlayer()
        #expect(smbWorld.engine.loadedAssets.last?.preferredStartupBufferSeconds == nil)
        try await smbWorld.closePlayerAndSlideOut()

        smbWorld.app.services.linkQuality.record(
            LinkSample(rttSeconds: 0.004, throughputBitsPerSecond: 300_000_000),
            for: AppWorld.smbRef.id.rawValue
        )
        folder.play(try #require(folder.media.first))
        _ = try await smbWorld.openPlayer()
        #expect(smbWorld.engine.loadedAssets.last?.preferredStartupBufferSeconds == 0.5)
        try await smbWorld.closePlayerAndSlideOut()
    }

    @Test("opening a browsed SMB or WebDAV file reuses its folder listing for sidecar subtitles without re-listing, while an unbrowsed WebDAV open overlaps PROPFIND with the video probe")
    func fileSidecarLookupReusesBrowseListingAndOverlapsUnbrowsedWebDAV() async throws {
        // Browsed SMB: playing a film reuses the folder listing (no second list, no extra sign-in)
        // and still surfaces sidecar subtitles from that listing.
        let smbWorld = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        smbWorld.nas.setFolder([
            FileEntry(name: "Heat.mp4", isDirectory: false, size: 1, modifiedAt: nil),
            FileEntry(name: "Heat.en.srt", isDirectory: false, size: 64, modifiedAt: nil),
        ], share: "Media")
        smbWorld.nas.setContents(AppWorld.mp4Bytes)
        let folder = await smbWorld.openFileFolder(AppWorld.smbRef, share: "Media")
        try await smbWorld.until { !folder.isLoading }
        let signInsAfterBrowse = smbWorld.nas.signIns
        let listsAfterBrowse = smbWorld.nas.listedPaths.count
        #expect(signInsAfterBrowse == 1)

        folder.play(try #require(folder.media.first))
        let smbPlayer = try await smbWorld.openPlayer()
        #expect(smbWorld.nas.signIns == signInsAfterBrowse)
        #expect(smbWorld.nas.listedPaths.count == listsAfterBrowse)
        #expect(smbPlayer.availableSubtitleTracks.contains { $0.displayName == "English" })
        try await smbWorld.closePlayerAndSlideOut()

        // Browsed WebDAV: playing a film reuses the folder listing (no PROPFIND on open) and still
        // surfaces its sidecar subtitle.
        let dav = FakeWebDAVServer()
        dav.addFile("Movies/Heat.mp4", contents: AppWorld.mp4Bytes)
        dav.addFile("Movies/Heat.en.srt", contents: Data("1\n00:00:01,000 --> 00:00:02,000\nHi\n".utf8))
        let data = WebDAVServerData(address: dav.address, username: dav.username, folders: ["Movies"])
        let davRef = AppWorld.webDAVRef(data)
        let davWorld = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")])
        let davFolder = await davWorld.openFileFolder(davRef, share: "Movies")
        try await davWorld.until { !davFolder.isLoading }
        let propfindsAfterBrowse = dav.requests.filter { $0.method == "PROPFIND" }.count
        let item = try #require(davFolder.media.first)

        davFolder.play(item)
        let davPlayer = try await davWorld.openPlayer()
        #expect(dav.requests.filter { $0.method == "PROPFIND" }.count == propfindsAfterBrowse)
        #expect(davPlayer.availableSubtitleTracks.contains { $0.displayName == "English" })
        try await davWorld.closePlayerAndSlideOut()

        // Unbrowsed WebDAV (no cached listing): PROPFIND, HEAD, and ranged GET arrive concurrently.
        dav.holdResponses()
        davWorld.app.playback.playFile(item, ref: davRef)
        let davOpening = Task { try await davWorld.openPlayer() }
        try await davWorld.until { dav.heldResponseCount == 3 }

        dav.releaseResponses()
        _ = try await davOpening.value
        try await davWorld.closePlayerAndSlideOut()
    }

    @Test("opening a file on SMB or WebDAV activates the audio session while resolving the file, and deactivates it when resolve fails")
    func fileAudioActivationAndResolveOverlap() async throws {
        // SMB
        let smbWorld = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        smbWorld.audioSession.activation.arm()
        await smbWorld.nas.fileGate.close()
        try await smbWorld.playSMBFilm()
        let smbOpening = Task { try await smbWorld.openPlayer() }

        await waitUntil("audio session activation never parked") { smbWorld.audioSession.activation.hasParked }
        try await smbWorld.until { () async in await smbWorld.nas.fileGate.arrivalCount >= 1 }

        smbWorld.audioSession.activation.open()
        await smbWorld.nas.fileGate.open()
        _ = try await smbOpening.value
        try await smbWorld.closePlayerAndSlideOut()

        // Resolve failure still deactivates the audio session cleanly.
        smbWorld.nas.setFileSizeOutcome(.fails(FileShareError.notFound))
        try await smbWorld.playSMBFilm()
        _ = try await smbWorld.openPlayerToItsError()
        #expect(smbWorld.audioSession.calls.last == .deactivate)

        // WebDAV
        let dav = FakeWebDAVServer()
        dav.addFile("Movies/Heat.mp4", contents: AppWorld.mp4Bytes)
        let data = WebDAVServerData(address: dav.address, username: dav.username, folders: ["Movies"])
        let davWorld = try await AppWorld.launch(savedWebDAV: [(data, "viewer-pass")])
        let davFolder = await davWorld.openFileFolder(AppWorld.webDAVRef(data), share: "Movies")
        try await davWorld.until { !davFolder.isLoading }

        davWorld.audioSession.activation.arm()
        dav.holdResponses()
        davFolder.play(try #require(davFolder.media.first))
        let davOpening = Task { try await davWorld.openPlayer() }

        await waitUntil("WebDAV audio session activation never parked") { davWorld.audioSession.activation.hasParked }
        try await davWorld.until { dav.heldResponseCount >= 1 }

        davWorld.audioSession.activation.open()
        dav.releaseResponses()
        _ = try await davOpening.value
        try await davWorld.closePlayerAndSlideOut()
    }

    @Test("launching the app probes device playback capabilities in the background before the first video opens")
    func launchPrewarmsCapabilitiesBeforeFirstPlay() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
            .movie("Heat", in: "Films", minutes: 170)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])

        try await world.until { () async in world.capabilityProbeCount == 1 }
        try await world.play("Heat", on: den)
        _ = try await world.openPlayer()

        #expect(world.capabilityProbeCount == 1)
    }
}
