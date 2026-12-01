import Foundation
import ParallaxCore
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Open timing", .timeLimit(.minutes(1)))
struct OpenTimingScenarios {
    @Test("an SMB film's open is recorded once, when its first frame plays, with no title or host in it")
    func smbOpenIsLoggedAtFirstPlaying() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()

        let seen = await world.nas.operationGate.arrivalCount
        await world.nas.operationGate.close()
        let opening = Task { try await world.openPlayer() }
        await world.nas.operationGate.awaitArrivals(seen + 1)
        world.clock.advance(by: .milliseconds(611))
        await world.nas.operationGate.open()
        _ = try await opening.value
        world.clock.advance(by: .milliseconds(400))
        try await world.streamPlays(at: .seconds(1), of: .seconds(600))
        world.clock.advance(by: .seconds(5))
        try await world.streamPlays(at: .seconds(6), of: .seconds(600))

        #expect(try await world.thisRunsRecords("PlayerOpen") == ["open → playing in 1011ms (resolve 611ms, load 400ms) source=smb origin=tap"])
    }

    @Test("a Jellyfin film's open is recorded once, when its first frame plays, with its delivery method")
    func jellyfinOpenIsLoggedAtFirstPlaying() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").movie("Heat", in: "Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.playback.play(ItemID(rawValue: den.itemID(of: "Heat")), in: try await world.session(on: den))

        _ = try await world.openPlayer()
        world.clock.advance(by: .milliseconds(1234))
        try await world.streamPlays(at: .seconds(1), of: .seconds(600))
        world.clock.advance(by: .seconds(5))
        try await world.streamPlays(at: .seconds(6), of: .seconds(600))

        #expect(try await world.thisRunsRecords("PlayerOpen") == ["open → playing in 1234ms (resolve 0ms, load 1234ms) source=jellyfin transport=directPlay origin=tap"])
    }

    @Test("a failed open leaves no record, and the retry's record is timed from the retry")
    func retryRecordsFromTheRetry() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        let player = try await world.openPlayer()
        world.clock.advance(by: .seconds(30))
        world.streamFailsToDecode()
        try await world.until { player.hasFailed }
        #expect(try await world.thisRunsRecords("PlayerOpen").isEmpty)

        await player.retry()
        try await world.until { world.engines.count == 2 && world.engine.calls.contains("play") }
        world.clock.advance(by: .milliseconds(250))
        try await world.streamPlays(at: .seconds(1), of: .seconds(600))

        let records = try await world.thisRunsRecords("PlayerOpen")
        #expect(records.count == 1)
        #expect(records.first?.hasPrefix("open → playing in 250ms ") == true)
        #expect(records.first?.hasSuffix(" origin=retry") == true)
    }

    @Test("an open that fails and is never retried leaves no record")
    func failedOpenLeavesNoRecord() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.playSMBFilm()
        let player = try await world.openPlayer()

        world.streamFailsToDecode()
        try await world.until { player.hasFailed }
        try await world.streamPlays(at: .seconds(1), of: .seconds(600))

        #expect(try await world.thisRunsRecords("PlayerOpen").isEmpty)
    }

}

private extension PlayerViewModel {
    var hasFailed: Bool {
        if case .failed = phase { true } else { false }
    }
}
