import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import Testing

/// A film's delivery owns the connection it reads through, and gives it back however the open
/// ends.
@MainActor
@Suite("File delivery", .timeLimit(.minutes(1)))
struct FileDeliveryScenarios {
    @Test("a Matroska file the player refuses gives its connection back, so the next film opens without signing in again")
    func refusedFileGivesItsConnectionBack() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm(contents: AppWorld.mkvBytes)
        try await world.openPlayerToItsError()
        try await world.closePlayerAndSlideOut()
        try await world.until { () async in world.nas.openFiles == 0 }
        let signedIn = world.nas.signIns

        try await world.playSMBFilm()
        try await world.openPlayer()

        #expect(world.nas.signIns == signedIn)
    }

    @Test("a file whose read is stuck past the probe deadline fails as a lost connection without waiting on the read, and gives its connection back")
    func stuckReadFailsAtTheDeadline() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        await world.nas.fileGate.close()
        try await world.playSMBFilm()
        let opening = Task { try await world.openPlayerToItsError() }
        try await world.clock.waitForSleep(dueIn: .seconds(4))
        world.clock.advance(by: .seconds(4))
        let player = try await opening.value
        guard case .failed(let error) = player.phase else {
            Issue.record("phase \(player.phase)")
            return
        }
        try await world.closePlayerAndSlideOut()
        await world.nas.fileGate.open()
        try await world.until { () async in world.nas.openFiles == 0 }
        let signedIn = world.nas.signIns

        try await world.playSMBFilm()
        try await world.openPlayer()

        #expect(error.diagnosticDescription == AppError.source(.connectionLost).diagnosticDescription)
        #expect(world.nas.signIns == signedIn)
    }
}
