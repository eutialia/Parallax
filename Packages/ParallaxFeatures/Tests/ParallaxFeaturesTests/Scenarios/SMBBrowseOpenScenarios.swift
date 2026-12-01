import ParallaxFeatures
import ParallaxFileBrowse
import Testing

/// A level opens once: what arrives while its share is still opening joins that open, and a new
/// password replaces it. Opening the share is the Keychain read of the saved password.
@MainActor
@Suite("SMB browse open", .timeLimit(.minutes(1)))
struct SMBBrowseOpenScenarios {
    @Test("recovering while the first open is still opening its share joins it and lists the root once")
    func recoverDuringOpenJoinsIt() async throws {
        let world = try await Self.launch()
        let level = world.app.makeFileBrowse(FileBrowsePath(ref: AppWorld.smbRef, share: "Media", path: ""))
        let readsBefore = world.passwordReads(of: AppWorld.smbRef)
        world.keychainIsSlowToUnlock(for: AppWorld.smbRef)

        let appearing = Task { await level.appear() }
        try await world.until { () async in world.keychainIsUnlocking }
        let recovering = Task { await level.recover() }
        for _ in 0..<5 { await Task.yield() }
        world.keychainUnlocks()
        await recovering.value
        appearing.cancel()
        await appearing.value
        try await world.until { level.folders.map(\.name) == ["Movies"] }

        #expect(world.passwordReads(of: AppWorld.smbRef) == readsBefore + 1)
        #expect(world.nas.listedPaths == ["/"])
    }

    @Test("an open that was opening its share under the old password never installs it over the reopened level")
    func reopenIsNotOvertakenByTheOlderOpen() async throws {
        let world = try await Self.launch()
        let level = world.app.makeFileBrowse(FileBrowsePath(ref: AppWorld.smbRef, share: "Media", path: ""))
        world.keychainIsSlowToUnlock(for: AppWorld.smbRef)
        let appearing = Task { await level.appear() }
        try await world.until { () async in world.keychainIsUnlocking }

        world.nas.acceptOnly(password: "changed-pass")
        let recovery = world.app.makePasswordRecovery(id: AppWorld.smbRef.id, data: AppWorld.smbRef.data) {}
        recovery.password = "changed-pass"
        recovery.submit()
        try await world.until { !recovery.isVerifying }
        await level.reopenAfterPasswordRecovery()
        try await world.until { level.folders.map(\.name) == ["Movies"] }
        let signIns = world.nas.signIns
        world.keychainUnlocks()
        for _ in 0..<50 { await Task.yield() }
        appearing.cancel()
        await appearing.value

        #expect(level.folders.map(\.name) == ["Movies"])
        #expect(world.nas.signIns == signIns)
    }

    private static func launch() async throws -> AppWorld {
        let world = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        world.nas.setFolder([FileEntry(name: "Movies", isDirectory: true, size: 0, modifiedAt: nil)], share: "Media")
        return world
    }
}
