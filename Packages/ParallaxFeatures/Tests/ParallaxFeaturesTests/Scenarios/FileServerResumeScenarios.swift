import CoreMedia
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import Testing

@MainActor
@Suite("Resume on file servers", .timeLimit(.minutes(1)))
struct FileServerResumeScenarios {
    // Changed: two servers with the same share and path shared one position.
    @Test("A resume position belongs to one server: two servers that have the same share and path each keep their own")
    func eachServerKeepsItsOwnPosition() async throws {
        let backup = SMBServerData(host: "backup.local", username: "ana", domain: "WORKGROUP", shares: ["Media"])
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2"), (backup, "hunter2")])
        try await world.playSMBFilm()
        try await world.openPlayer()
        try await world.streamIsReady(duration: .seconds(7200))
        try await world.streamPlays(at: .seconds(1800), of: .seconds(7200))
        try await world.closePlayerAndSlideOut()

        try await world.playSMBFilm(on: makeSMBRef(backup))
        try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.startTime == nil)
        try await world.streamIsReady(duration: .seconds(7200))
        try await world.streamPlays(at: .seconds(600), of: .seconds(7200))
        try await world.closePlayerAndSlideOut()

        try await world.playSMBFilm()
        try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.startTime == .seconds(1800))
    }

    @Test("A position saved before positions carried their server resumes on the SMB server that plays it first, and only there")
    func anItemOnlyPositionIsAdoptedOnce() async throws {
        let backup = SMBServerData(host: "backup.local", username: "ana", domain: "WORKGROUP", shares: ["Media"])
        let world = try await AppWorld.launch(
            savedSMB: [(AppWorld.smbServer, "hunter2"), (backup, "hunter2")],
            savedDefaults: ["smb.resume.v1": ["Media:Heat.mp4": ["pos": 1800.0, "at": 1_705_336_200.0]]])

        try await world.playSMBFilm()
        try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.startTime == .seconds(1800))
        try await world.closePlayerAndSlideOut()

        try await world.playSMBFilm(on: makeSMBRef(backup))
        try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.startTime == nil)
    }

    // Changed: a save was stamped with the device's time, not the app's clock, so its age could
    // not be read on the clock the rest of the app runs on.
    @Test("Past the cap of saved positions, the one saved longest ago on the app's clock gives way to a new one")
    func theOldestPositionGivesWay() async throws {
        let century = Duration.seconds(100 * 365 * 86_400)
        let savedAt = AppWorld.wallClockOrigin.addingTimeInterval(century / .seconds(1)).timeIntervalSince1970
        let server = AppWorld.smbRef.id.rawValue
        var saved = ["\(server)\nMedia:Heat.mp4": ["pos": 1800.0, "at": savedAt - 86_400]]
        for n in 1..<500 { saved["\(server)\nMedia:Film \(n).mp4"] = ["pos": 600.0, "at": savedAt - 3_600] }
        let world = try await AppWorld.launch(
            savedSMB: [(AppWorld.smbServer, "hunter2")], savedDefaults: ["file.resume.v2": saved])
        world.clock.advance(by: century)

        try await world.playSMBFilm(named: "Ronin.mp4")
        try await world.openPlayer()
        try await world.streamIsReady(duration: .seconds(7200))
        try await world.streamPlays(at: .seconds(900), of: .seconds(7200))
        try await world.closePlayerAndSlideOut()

        try await world.playSMBFilm(named: "Ronin.mp4")
        try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.startTime == .seconds(900))
        try await world.closePlayerAndSlideOut()
        try await world.playSMBFilm()
        try await world.openPlayer()
        #expect(world.engine.loadedAssets.last?.startTime == nil)
    }

    @Test("Closing a film near its end forgets its position when the film's length is known, and keeps it when it is not",
          arguments: [(true, CMTime?.none), (false, CMTime?.some(.seconds(5900)))])
    func nearTheEndNeedsAKnownLength(lengthKnown: Bool, resumesAt: CMTime?) async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        try await world.openPlayer()
        world.engine.push(.playing(5900, duration: lengthKnown ? .seconds(6000) : .indefinite))
        try await world.engine.settle()
        try await world.closePlayerAndSlideOut()

        try await world.playSMBFilm()
        try await world.openPlayer()

        #expect(world.engine.loadedAssets.last?.startTime == resumesAt)
    }

    @Test("A film that ends right after a position was saved starts from the beginning next time")
    func anEndedFilmIsNotResumed() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        try await world.openPlayer()
        world.engine.push(.playing(100, duration: .seconds(6000)))
        world.streamEnds()
        try await world.until { world.app.playback.request == nil }
        try await world.closePlayerAndSlideOut()

        try await world.playSMBFilm()
        try await world.openPlayer()

        #expect(world.engine.loadedAssets.last?.startTime == nil)
    }

    @Test("A playing film saves its position at most every 10 seconds, so an app killed mid-film resumes from the last save",
          arguments: [(Duration.seconds(9), CMTime.seconds(100)), (.seconds(10), .seconds(110))])
    func savesAreTenSecondsApart(later: Duration, resumesAt: CMTime) async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        try await world.openPlayer()
        try await world.streamPlays(at: .seconds(100), of: .seconds(6000))
        world.clock.advance(by: later)
        try await world.streamPlays(at: .seconds(100) + later, of: .seconds(6000))
        try await world.until { () async in world.savedFilmPositions["Media:Heat.mp4"] == resumesAt.seconds }

        await world.relaunch()
        try await world.playSMBFilm()
        try await world.openPlayer()

        #expect(world.engine.loadedAssets.last?.startTime == resumesAt)
    }

    @Test("Playing a film on a file server reports nothing to a signed-in Jellyfin server")
    func fileServerPlayReportsNothingToJellyfin() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")], savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        try await world.openPlayer()
        try await world.streamPlays(at: .seconds(10), of: .seconds(6000))
        world.engine.push(.paused(20, duration: .seconds(6000)))
        world.streamEnds()
        try await world.until { world.app.playback.request == nil }
        try await world.closePlayerAndSlideOut()

        #expect(den.playbackRequests.isEmpty)
        #expect(den.playbackReports.isEmpty)
    }
}
