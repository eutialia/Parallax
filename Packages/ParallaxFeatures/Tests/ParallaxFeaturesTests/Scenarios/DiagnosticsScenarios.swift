import Foundation
import ParallaxCore
import ParallaxFeatures
import Testing

/// Settings → Diagnostics and its handoff screen, on the real retained log in the world's scratch
/// directory and a handoff listener the scenario holds.
@MainActor
@Suite("Diagnostics", .timeLimit(.minutes(1)))
struct DiagnosticsScenarios {
    @Test("The debug flush on the Diagnostics screen drops the idle SMB connections, as a return to the foreground does")
    func flushProbeDropsIdleConnections() async throws {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        _ = await world.openFileFolder(AppWorld.smbRef, share: "Media")
        let diagnostics = world.app.makeDiagnostics()
        try await world.until { () async in world.nas.openConnections == 1 }

        await diagnostics.flushSMBConnections()

        try await world.until { () async in world.nas.openConnections == 0 }
    }

    @Test("A flush is written into this run's log on either side, stamped with the wall clock")
    func flushIsInThisRunsLog() async throws {
        let world = try await AppWorld.launch()
        world.clock.advance(by: .seconds(90))

        await world.app.makeDiagnostics().flushSMBConnections()

        let flush = try await world.thisRunsRecords("AppLifecycle")
        #expect(flush.count == 2)
        #expect(flush.first?.hasPrefix("→ foreground SMB flush ") == true)
        #expect(flush.last?.hasPrefix("← foreground SMB flush ") == true)
        #expect(flush.allSatisfy { $0.hasSuffix(" at=2027-01-15T08:01:30Z") })
        #expect(try await world.thisRunsLog().contains("[+     90.000] N [AppLifecycle]"))
    }

    @Test("Logging turned off keeps lines out of this run, and turned back on later resumes the same run")
    func loggingOffThenOn() async throws {
        let world = try await AppWorld.launch()
        let diagnostics = world.app.makeDiagnostics()

        diagnostics.toggleLogging()
        await diagnostics.flushSMBConnections()
        world.clock.advance(by: .seconds(2))
        diagnostics.toggleLogging()
        await diagnostics.flushSMBConnections()
        await diagnostics.reload()

        guard case .runs(let rows, _) = diagnostics.savedRuns else {
            Issue.record("a run that logged lists as \(diagnostics.savedRuns)")
            return
        }
        #expect(rows.count == 1)
        #expect(diagnostics.loggingValue == "On")
        let flush = try await world.thisRunsRecords("AppLifecycle")
        #expect(flush.count == 2)
        #expect(flush.allSatisfy { $0.hasSuffix(" at=2027-01-15T08:00:02Z") })
    }

    @Test("Turning logging off while the saved runs load keeps it off once they land")
    func toggleDuringReloadSticks() async throws {
        let world = try await AppWorld.launch()
        let diagnostics = world.app.makeDiagnostics()
        let reloading = Task { await diagnostics.reload() }
        // The reload runs up to its read of the disk, which leaves the main actor.
        await Task.yield()

        diagnostics.toggleLogging()
        await reloading.value

        #expect(diagnostics.loggingValue == "Off")
    }

    @Test("Logging turned off is still off on the next launch")
    func loggingOffSticks() async throws {
        let world = try await AppWorld.launch()
        world.app.makeDiagnostics().toggleLogging()

        await world.relaunch()

        #expect(world.app.makeDiagnostics().loggingValue == "Off")
    }

    @Test("A launch with logging off keeps no run and says so; turning it on starts this run")
    func launchWithLoggingOff() async throws {
        let world = try await AppWorld.launch(savedDefaults: ["diagnostics.retainedLogging.enabled": false])
        let diagnostics = world.app.makeDiagnostics()
        await diagnostics.reload()
        #expect(diagnostics.savedRuns == .none(note: "Logging off"))
        #expect(diagnostics.loggingValue == "Off")

        diagnostics.toggleLogging()
        await diagnostics.reload()

        guard case .runs(let rows, _) = diagnostics.savedRuns else {
            Issue.record("logging turned on lists \(diagnostics.savedRuns)")
            return
        }
        #expect(rows.map { $0.title.hasSuffix(" (this run)") } == [true])
        #expect(diagnostics.loggingValue == "On")
    }

    @Test("The saved runs say which is this one, how big each is and which crashed, newest first")
    func savedRunsAreNamed() async throws {
        let world = try await AppWorld.launch(savedRuns: [Self.crashedRunName: Self.crashedRunLog])
        let diagnostics = world.app.makeDiagnostics()

        await diagnostics.reload()

        guard case .runs(let rows, let footer) = diagnostics.savedRuns else {
            Issue.record("two saved runs list as \(diagnostics.savedRuns)")
            return
        }
        #expect(rows.map(\.id).last == Self.crashedRunName)
        #expect(rows.first?.id.hasPrefix("session-20270115-080000-") == true)
        #expect(rows.map(\.endedInCrash) == [false, true])
        #expect(rows.map { $0.title.hasSuffix(" (this run)") } == [true, false])
        #expect(rows.last?.subtitle == "Crashed · 2 kB")
        #expect(rows.first?.subtitle.hasPrefix("Crashed") == false)
        #expect(footer == "Newest first. The last 5 runs are kept.")
    }

    @Test("A launch keeps the four newest earlier runs beside its own and deletes the rest")
    func launchPrunesOldRuns() async throws {
        let earlier = (1...6).map { "session-2027010\($0)-120000-\($0).log" }
        let world = try await AppWorld.launch(savedRuns: Dictionary(uniqueKeysWithValues: earlier.map { ($0, "run") }))
        let diagnostics = world.app.makeDiagnostics()

        await diagnostics.reload()

        guard case .runs(let rows, _) = diagnostics.savedRuns else {
            Issue.record("seven runs list as \(diagnostics.savedRuns)")
            return
        }
        #expect(rows.dropFirst().map(\.id) == earlier.reversed().prefix(4).map { $0 })
    }

    @Test("Delete Logs leaves only this run")
    func deleteLeavesThisRun() async throws {
        let world = try await AppWorld.launch(savedRuns: [Self.crashedRunName: Self.crashedRunLog])
        let diagnostics = world.app.makeDiagnostics()

        await diagnostics.deleteLogs()

        guard case .runs(let rows, _) = diagnostics.savedRuns else {
            Issue.record("this run lists as \(diagnostics.savedRuns)")
            return
        }
        #expect(rows.map { $0.title.hasSuffix(" (this run)") } == [true])
        #expect(try await world.thisRunsLog().hasPrefix("================ Parallax diagnostics session"))
    }

    @Test("A run that crashed opens on its crash line, under the run's name, with its log below")
    func crashedRunPage() async throws {
        let world = try await AppWorld.launch(savedRuns: [Self.crashedRunName: Self.crashedRunLog])
        let diagnostics = world.app.makeDiagnostics()
        await diagnostics.reload()
        guard case .runs(let rows, _) = diagnostics.savedRuns else {
            Issue.record("two saved runs list as \(diagnostics.savedRuns)")
            return
        }
        try #require(rows.count == 2)
        let page = world.app.makeDiagnosticsSession(rows[1].session)

        await page.load()

        #expect(page.title == rows[1].title)
        #expect(page.crashSummary == "*** PARALLAX CRASH *** signal=SIGSEGV")
        #expect(page.log == .loaded(Self.crashedRunLog))
        #expect(world.app.makeDiagnosticsSession(rows[0].session).crashSummary == nil)
    }

    @Test("This run's page opens on the session header, started at the wall clock's time")
    func thisRunsPage() async throws {
        let world = try await AppWorld.launch()

        let log = try await world.thisRunsLog()

        #expect(log.hasPrefix("================ Parallax diagnostics session ================\nstarted: 2027-01-15T08:00:00Z\n"))
    }

    @Test("A run's page says its log is loading until the log has been read")
    func runPageLoads() async throws {
        let world = try await AppWorld.launch(savedRuns: [Self.crashedRunName: Self.crashedRunLog])
        let diagnostics = world.app.makeDiagnostics()
        await diagnostics.reload()
        guard case .runs(let rows, _) = diagnostics.savedRuns else {
            Issue.record("two saved runs list as \(diagnostics.savedRuns)")
            return
        }
        try #require(rows.count == 2)
        let page = world.app.makeDiagnosticsSession(rows[1].session)
        #expect(page.log == .loading)

        await page.load()

        #expect(page.log == .loaded(Self.crashedRunLog))
    }

    @Test("Share Logs hands over every run in one file in the device's temporary files, newest first, marking this one and the crashed one")
    func shareLogs() async throws {
        let world = try await AppWorld.launch(savedRuns: [Self.crashedRunName: Self.crashedRunLog])
        await world.app.makeDiagnostics().flushSMBConnections()

        let file = try await world.app.makeDiagnostics().export()

        let report = try String(contentsOf: file, encoding: .utf8)
        #expect(file.lastPathComponent == "Parallax-Diagnostics-20270115-080000.txt")
        #expect(file.deletingLastPathComponent().path() == world.temporaryDirectory.path())
        #expect(report.hasPrefix("Parallax diagnostics export 2027-01-15T08:00:00Z\nsessions: 2\n"))
        let thisRun = try #require(report.range(of: " (current)\n"))
        let crashed = try #require(report.range(of: "session \(Self.crashedRunName) [CRASHED]\n"))
        #expect(thisRun.lowerBound < crashed.lowerBound)
        #expect(report.contains("→ foreground SMB flush"))
        #expect(report.hasSuffix(Self.crashedRunLog))
    }

    @Test("A handoff listener that finishes binding after its screen left is stopped and never shown")
    func leavingMidStartStopsTheListener() async throws {
        let world = try await AppWorld.launch()
        let handoff = world.app.makeDiagnosticsHandoff()
        await world.diagnostics.binding.close()
        let screen = Task { await handoff.run() }
        await world.diagnostics.binding.awaitArrivals()

        screen.cancel()
        await world.diagnostics.binding.open()
        await screen.value

        #expect(!world.diagnostics.isListening)
        guard case .starting = handoff.phase else {
            Issue.record("the screen left mid-start but shows \(handoff.phase)")
            return
        }
    }

    @Test("While it serves, the handoff screen shows the address to type and says leaving stops it")
    func handoffShowsItsAddress() async throws {
        let world = try await AppWorld.launch()
        let handoff = world.app.makeDiagnosticsHandoff()
        #expect(handoff.address == nil)
        #expect(handoff.footer == "Both devices must be on the same network.")

        world.mount { await handoff.run() }

        try await world.until { handoff.address == "http://phone.local:1/token" }
        #expect(handoff.footer == "Both devices must be on the same network. This stops as soon as you leave this screen.")
    }

    @Test("A handoff whose listener dies while the screen is up says the network connection was lost, and shows no address")
    func handoffLosesTheNetwork() async throws {
        let world = try await AppWorld.launch()
        let handoff = world.app.makeDiagnosticsHandoff()
        world.mount { await handoff.run() }
        try await world.until { if case .serving = handoff.phase { true } else { false } }

        await world.diagnostics.loseNetwork()

        try await world.until { if case .failed("Lost the network connection") = handoff.phase { true } else { false } }
        #expect(handoff.address == nil)
        #expect(handoff.footer == "Both devices must be on the same network.")
    }

    @Test("The handoff serves the same report Share Logs hands over")
    func handoffServesTheReport() async throws {
        let world = try await AppWorld.launch(savedRuns: [Self.crashedRunName: Self.crashedRunLog])
        let handoff = world.app.makeDiagnosticsHandoff()

        world.mount { await handoff.run() }
        try await world.until { handoff.address != nil }

        let served = try #require(world.diagnostics.exports.first)
        #expect(served.fileName == "Parallax-Diagnostics-20270115-080000.txt")
        #expect(String(decoding: served.payload, as: UTF8.self).contains("session \(Self.crashedRunName) [CRASHED]\n"))
    }

    private static let crashedRunName = "session-20270114-230000-7.log"
    /// Two thousand bytes, the crash line among them.
    private static let crashedRunLog: String = {
        let head = "[+   3.000] N [AppLifecycle] main launch\n*** PARALLAX CRASH *** signal=SIGSEGV\n"
        return head + String(repeating: "x", count: 2_000 - head.utf8.count - 1) + "\n"
    }()
}
