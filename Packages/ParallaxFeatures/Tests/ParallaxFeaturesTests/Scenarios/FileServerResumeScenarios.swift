import ParallaxJellyfin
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
}
