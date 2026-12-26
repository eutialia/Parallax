import CoreMedia
import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

/// Opening a title and reporting its play, entered where ParallaxFeatures enters:
/// `PlaybackInfoServiceStore.service(for:)`, over the fake server and the test clock.
@Suite("Playing from Jellyfin", .timeLimit(.minutes(1)))
struct PlaybackCases {
    private static func den() -> FakeJellyfinServer {
        FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films", minutes: 170)
    }

    private struct Opened {
        let stack: JellyfinStack
        let service: PlaybackInfoService
        let resolved: ResolvedPlayback
    }

    private static func open(
        _ title: String = "Heat", on server: FakeJellyfinServer, startSeconds: Double? = nil, stack: JellyfinStack = JellyfinStack()
    ) async throws -> Opened {
        let service = await stack.player(server.session(signedInAs: "ana"))
        let resolved = try await service.resolve(
            item: ItemID(rawValue: server.itemID(of: title)),
            capabilities: .phone,
            startTime: startSeconds.map { CMTime(seconds: $0, preferredTimescale: 600) }
        )
        return Opened(stack: stack, service: service, resolved: resolved)
    }

    private static func beat(_ seconds: Int, paused: Bool = false, of resolved: ResolvedPlayback) -> ProgressBeat {
        ProgressBeat(
            positionTicks: seconds * PlaybackInfoService.ticksPerSecond,
            isPaused: paused,
            method: resolved.method,
            itemID: resolved.itemID,
            mediaSourceID: resolved.mediaSourceID,
            playSessionID: resolved.playSessionID
        )
    }

    // MARK: - Opening

    @Test("A direct-play title streams the file as it is, keyed and named for this play session")
    func directPlay() async throws {
        let den = Self.den()

        let opened = try await Self.open(on: den, startSeconds: 2520)

        let url = opened.resolved.url
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name.lowercased(), $0.value ?? "") })
        #expect(opened.resolved.method == .directPlay)
        #expect(url.host == den.url.host)
        #expect(url.path.hasPrefix("/Videos/\(den.itemID(of: "Heat"))/stream."))
        #expect(query["static"] == "true")
        #expect(query["mediasourceid"] == opened.resolved.mediaSourceID)
        #expect(query["playsessionid"] == opened.resolved.playSessionID)
        #expect(query["deviceid"] == (await opened.stack.deviceID))
        #expect(query["starttimeticks"] == "\(2520 * PlaybackInfoService.ticksPerSecond)")
        #expect(query["apikey"] == den.requests.last?.token)
        #expect(den.playbackRequests.last?.startSeconds == 2520)
        #expect(CMTimeGetSeconds(opened.resolved.runtime ?? .zero) == 170 * 60)
    }

    @Test("A source in ffprobe's container list reads as the first container the device knows")
    func containerList() async throws {
        let opened = try await Self.open(on: Self.den())

        #expect(opened.resolved.container == .mov)
    }

    @Test("A transcode streams the server's playlist and names why the server transcodes")
    func transcode() async throws {
        let den = Self.den()
            .streams("Heat", by: .transcode)
            .transcodeReasons(of: "Heat", ["ContainerNotSupported", "AudioCodecNotSupported"])

        let opened = try await Self.open(on: den)

        #expect(opened.resolved.method == .transcode)
        #expect(opened.resolved.url.host == den.url.host)
        #expect(opened.resolved.url.path == "/videos/\(den.itemID(of: "Heat"))/master.m3u8")
        #expect(opened.resolved.transcodeReasons == ["ContainerNotSupported", "AudioCodecNotSupported"])
    }

    @Test("A title's audio tracks reach the player named as the server names them, with its default")
    func audioTracks() async throws {
        let den = Self.den().streams("Heat", audio: [
            .init(language: "eng", title: "English - AAC - Stereo"),
            .init(language: "jpn", title: "Japanese - AC3 - 5.1", codec: "ac3", channels: 6),
        ])

        let opened = try await Self.open(on: den)

        let audio = opened.resolved.mediaStreams.filter { $0.kind == .audio }
        #expect(audio.map(\.displayTitle) == ["English - AAC - Stereo", "Japanese - AC3 - 5.1"])
        #expect(audio.map(\.channels) == [2, 6])
        #expect(opened.resolved.defaultAudioStreamIndex == audio.first?.index)
        #expect(opened.resolved.mediaStreams.first { $0.kind == .video }?.codec == "h264")
    }

    @Test("A negotiation the server fails is a server error the player can show")
    func failedNegotiation() async throws {
        let den = Self.den()
        den.failNextPlaybackInfo()

        await expectAppError(.server(statusCode: 500, message: nil)) { try await Self.open(on: den) }
    }

    @Test("A negotiation with a server that can't be reached fails as a network error")
    func unreachableNegotiation() async throws {
        let den = Self.den()
        let stack = JellyfinStack()
        let service = await stack.player(den.session(signedInAs: "ana"))
        let heat = ItemID(rawValue: den.itemID(of: "Heat"))
        den.goOffline(failingWith: .timedOut)

        await expectAppError(.network(URLError(.timedOut))) {
            try await service.resolve(item: heat, capabilities: .phone, startTime: nil)
        }
    }

    @Test("A negotiation that offers no source fails as an error, not as something unplayable")
    func noSource() async throws {
        let den = Self.den().playbackInfo(of: "Heat", answers: #"{"MediaSources": [], "PlaySessionId": "play-1"}"#)

        let error = await #expect(throws: AppError.self) { try await Self.open(on: den) }
        #expect(error?.retryCanSucceed == true)
    }

    @Test("A stream without an index never reaches the player, and a kind it doesn't know reads as other")
    func indexlessStreams() async throws {
        let den = Self.den().playbackInfo(of: "Heat", answers: """
            {"PlaySessionId": "play-1", "MediaSources": [{"Id": "source-1", "Container": "mp4", "MediaStreams": [
                {"Type": "Audio", "Codec": "aac"}, {"Type": "EmbeddedImage", "Index": 9}
            ]}]}
            """)

        let opened = try await Self.open(on: den)

        #expect(opened.resolved.mediaStreams.map(\.index) == [9])
        #expect(opened.resolved.mediaStreams.map(\.kind) == [.other])
    }

    // MARK: - Reporting

    @Test("A start, the first progress beat, one beat per 10 s window and the stop reach the server")
    func reportsInTheirWindows() async throws {
        let den = Self.den()
        let opened = try await Self.open(on: den)
        let (service, resolved, clock) = (opened.service, opened.resolved, opened.stack.clock)

        await service.reportStart(Self.beat(0, of: resolved))
        await service.reportProgress(Self.beat(1, of: resolved))
        for second in 2 ... 25 {
            clock.advance(by: .seconds(1))
            await service.reportProgress(Self.beat(second, of: resolved))
        }
        await service.reportStopped(Self.beat(25, paused: true, of: resolved))

        #expect(den.playbackReports == [
            .init(.started, "Heat", at: 0), .init(.progress, "Heat", at: 1),
            .init(.progress, "Heat", at: 11), .init(.progress, "Heat", at: 21), .init(.stopped, "Heat", at: 25),
        ])
    }

    @Test("A pause reaches the server at once, inside the window")
    func pauseAtOnce() async throws {
        let den = Self.den()
        let opened = try await Self.open(on: den)
        let (service, resolved, clock) = (opened.service, opened.resolved, opened.stack.clock)

        await service.reportStart(Self.beat(0, of: resolved))
        await service.reportProgress(Self.beat(1, of: resolved))
        clock.advance(by: .seconds(2))
        await service.reportProgress(Self.beat(3, paused: true, of: resolved))

        #expect(den.playbackReports.map(\.seconds) == [0, 1, 3])
        #expect(den.reportedPaused("Heat") == true)
        #expect(den.requests(to: "/Sessions/Playing/Progress").count == 2)
    }

    @Test("A seek reaches the server at once, forward or back, inside the window")
    func seekAtOnce() async throws {
        let den = Self.den()
        let opened = try await Self.open(on: den)
        let (service, resolved, clock) = (opened.service, opened.resolved, opened.stack.clock)

        await service.reportStart(Self.beat(0, of: resolved))
        await service.reportProgress(Self.beat(1, of: resolved))
        clock.advance(by: .seconds(1))
        await service.reportProgress(Self.beat(2, of: resolved))
        clock.advance(by: .seconds(1))
        await service.reportProgress(Self.beat(1800, of: resolved))
        clock.advance(by: .seconds(1))
        await service.reportProgress(Self.beat(600, of: resolved))

        #expect(den.playbackReports.map(\.seconds) == [0, 1, 1800, 600])
        #expect(den.resumeSeconds(of: "Heat") == 600)
    }

    @Test("A second play on the same service reports its first beat at once")
    func secondPlay() async throws {
        let den = Self.den()
        let opened = try await Self.open(on: den)
        let (service, resolved, clock) = (opened.service, opened.resolved, opened.stack.clock)

        await service.reportStart(Self.beat(0, of: resolved))
        await service.reportProgress(Self.beat(1, of: resolved))
        await service.reportStopped(Self.beat(1, of: resolved))
        clock.advance(by: .seconds(2))
        await service.reportStart(Self.beat(0, of: resolved))
        await service.reportProgress(Self.beat(0, of: resolved))

        #expect(den.playbackReports.map(\.seconds) == [0, 1, 1, 0, 0])
    }

    @Test("Playing at twice the speed is not taken for a seek")
    func fastPlayIsNoSeek() async throws {
        let den = Self.den()
        let opened = try await Self.open(on: den)
        let (service, resolved, clock) = (opened.service, opened.resolved, opened.stack.clock)

        await service.reportStart(Self.beat(0, of: resolved))
        await service.reportProgress(Self.beat(0, of: resolved))
        for step in 1 ... 8 {
            clock.advance(by: .seconds(1))
            await service.reportProgress(Self.beat(step * 2, of: resolved))
        }

        #expect(den.playbackReports.map(\.seconds) == [0, 0])
    }

    @Test("A report the server fails is dropped and playback reporting carries on")
    func failedReportIsDropped() async throws {
        let den = Self.den()
        let opened = try await Self.open(on: den)
        den.goOffline()

        await opened.service.reportStart(Self.beat(0, of: opened.resolved))
        await opened.service.reportStopped(Self.beat(5, of: opened.resolved))
        den.comeBackOnline()
        await opened.service.reportStart(Self.beat(5, of: opened.resolved))

        #expect(den.playbackReports == [.init(.started, "Heat", at: 5)])
    }

    @Test("The keepalive and the transcode kill name this device's play session")
    func pingAndKill() async throws {
        let den = Self.den().streams("Heat", by: .transcode)
        let opened = try await Self.open(on: den)

        await opened.service.pingSession(playSessionID: opened.resolved.playSessionID)
        await opened.service.stopEncoding(playSessionID: opened.resolved.playSessionID)

        let ping = try #require(den.requests(to: "/Sessions/Playing/Ping").first)
        let kill = try #require(den.requests(to: "/Videos/ActiveEncodings").first)
        #expect(ping.values("playSessionId") == [opened.resolved.playSessionID])
        #expect(kill.method == "DELETE")
        #expect(kill.values("playSessionId") == [opened.resolved.playSessionID])
        #expect(kill.values("deviceId") == [await opened.stack.deviceID])
    }

    // MARK: - The live transcode

    @Test("The live transcode reads as the server reports it for this device, and as nothing before it runs")
    func liveTranscode() async throws {
        let den = Self.den()
            .streams("Heat", by: .transcode)
            .transcodeJob(of: "Heat", .init(copiesVideo: true, copiesAudio: nil, videoCodec: "hevc", audioCodec: "aac",
                                             reasons: [.audioCodecNotSupported]))
        let stack = JellyfinStack()
        let before = await stack.player(den.session(signedInAs: "ana")).transcodingDelivery(playSessionID: "none")
        let opened = try await Self.open(on: den, stack: stack)

        let delivery = await opened.service.transcodingDelivery(playSessionID: opened.resolved.playSessionID)

        #expect(before == nil)
        #expect(delivery == TranscodeDelivery(isVideoDirect: true, isAudioDirect: false, videoCodec: "hevc",
                                              audioCodec: "aac", transcodeReasons: ["AudioCodecNotSupported"]))
        #expect(den.requests(to: "/Sessions").last?.values("deviceId") == [await stack.deviceID])
    }

    @Test("A live-transcode question the server fails reads as nothing")
    func liveTranscodeFails() async throws {
        let den = Self.den().streams("Heat", by: .transcode).transcodeJob(of: "Heat", .init(copiesVideo: true, copiesAudio: true))
        let opened = try await Self.open(on: den)
        den.fail(.sessions, status: 500)

        #expect(await opened.service.transcodingDelivery(playSessionID: opened.resolved.playSessionID) == nil)
    }

    // MARK: - Remembering the audio pick

    @Test("Picking an audio track saves its language on the server, once")
    func audioPickSaved() async throws {
        let den = Self.den().audioSettings(language: "jpn", for: "ana")
        let opened = try await Self.open(on: den)

        await opened.service.rememberTrackSelection(.audio(languageCode: "en"))
        await opened.service.rememberTrackSelection(.audio(languageCode: "eng"))

        #expect(den.audioLanguage(of: "ana") == "eng")
        #expect(den.configurationWrites == 1)
    }

    @Test("Choosing any audio language clears the saved one")
    func anyAudioLanguageClearsTheSavedOne() async throws {
        let den = Self.den().audioSettings(language: "jpn", for: "ana")

        try await Self.open(on: den).service.rememberTrackSelection(.audio(languageCode: nil))

        #expect(den.audioLanguage(of: "ana") == nil)
        #expect(den.configurationWrites == 1)
    }

    @Test("An audio language writes nothing for a user who keeps picks unremembered, or settings that fail to read")
    func audioPickNotSaved() async throws {
        let optedOut = Self.den().audioSettings(language: "jpn", remembersPicks: false, for: "ana")
        let unreadable = Self.den().audioSettings(language: "jpn", for: "ana")
        unreadable.failConfigurationReads()

        try await Self.open(on: optedOut).service.rememberTrackSelection(.audio(languageCode: "eng"))
        try await Self.open(on: unreadable).service.rememberTrackSelection(.audio(languageCode: "eng"))

        #expect([optedOut, unreadable].map(\.configurationWrites) == [0, 0])
        #expect(optedOut.audioLanguage(of: "ana") == "jpn")
    }

    // MARK: - One service per server

    @Test("A server keeps one service while its token lives, and a new token gets a fresh one")
    func oneServicePerToken() async throws {
        let den = Self.den()
        let stack = JellyfinStack()
        let session = den.session(signedInAs: "ana")

        let first = await stack.player(session)
        let again = await stack.player(session)
        let rotated = await stack.player(den.session(signedInAs: "ana"))

        #expect(first === again)
        #expect(first !== rotated)
    }
}
