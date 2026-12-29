import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import ParallaxPlayback
import ParallaxPlaybackTestSupport
import ParallaxTestPolling
import Synchronization
import Testing

/// The real `AppModel` on fake edges. Scenarios drive it through the methods the views call and
/// assert on the state the views render.
///
/// Faked: the Keychain, `UserDefaults` (in memory), the storage and caches directories (a
/// scratch directory), the Jellyfin transport (`FakeJellyfinServer`s), the LAN discovery broadcast,
/// the SMB server under the app's own pool (`nas`), Bonjour browsing, the clock, reachability
/// (scripted, online until told otherwise), the display's HDR support and its eligibility changes,
/// what AVPlayer plays, the audio session, the playback engines
/// (`engines`), Now Playing, the display and the diagnostics handoff's listener (`diagnostics`). The
/// retained diagnostics log is the real one, on the scratch directory and the test clock.
@MainActor
final class AppWorld {
    private(set) var app: AppModel
    let clock: TestClock
    /// Every SMB host the app connects to; scenarios script one NAS.
    let nas: InMemorySMBServer
    /// Every playback engine the app built, in build order. The last one is playing.
    let engines: EngineLedger
    /// The shared audio session every player activates and deactivates.
    let audioSession: RecordingAudioSession
    /// Every Now Playing the app built, one per player.
    let nowPlayings: NowPlayingLedger
    private let keychain: FakeKeychain
    private let lan: ScriptedLAN
    private let bonjour: ScriptedBonjour
    private let reachability: ScriptedReachability
    private let display: ScriptedDisplay
    /// The diagnostics handoff's network listener.
    let diagnostics: ScriptedDiagnosticsHandoff

    /// How many times the device's playback capabilities have been probed since launch.
    var capabilityProbeCount: Int { display.probeCount }

    private let environment: AppEnvironment
    /// The servers live as long as the world: their stub hosts route only while they exist.
    private let servers: [FakeJellyfinServer]
    private let storageDirectory: URL
    /// The device's temporary files, where the diagnostics export is written for a share.
    var temporaryDirectory: URL { Self.temporaryDirectory(in: storageDirectory) }
    private static func temporaryDirectory(in storage: URL) -> URL {
        storage.appending(path: "tmp", directoryHint: .isDirectory)
    }
    var thumbnailCacheDirectory: URL {
        storageDirectory.appending(path: "Caches/SMBThumbnails", directoryHint: .isDirectory)
    }
    /// A file on a saved server, as the thumbnail cache names its files: by server, share, path,
    /// size and modification time.
    struct ListedFile {
        let ref: FileServerRef
        var share = "Media"
        let path: String
        let size: Int64
        var modifiedAt: Date?
    }

    /// The cache's name for `file`'s thumbnail before names carried their server, without extension.
    private func unprefixedThumbnailBase(of file: ListedFile) -> URL {
        let hash = Data("\(file.ref.id.rawValue)\u{0}\(file.share)\u{0}\(file.path)".utf8).sha256Hex
        let mtime = file.modifiedAt.map { String(Int64($0.timeIntervalSince1970.rounded())) } ?? "na"
        return thumbnailCacheDirectory.appending(path: "\(hash)-\(file.size)-\(mtime)")
    }

    /// Leaves for `file` the failure marker builds that grabbed frames through AVFoundation wrote: a
    /// `.fail` beside the thumbnails, named as the cache names the file's thumbnails, holding nine
    /// attempts with the last one just now, which those builds backed off for a day.
    func leaveOldRouteFailureMarker(for file: ListedFile) throws -> URL {
        let marker = unprefixedThumbnailBase(of: file).appendingPathExtension("fail")
        try FileManager.default.createDirectory(at: thumbnailCacheDirectory, withIntermediateDirectories: true)
        try Data("9\n\(Int64(environment.now().timeIntervalSince1970))".utf8).write(to: marker)
        return marker
    }
    /// Leaves for `file` the thumbnail builds before names carried their server wrote: `frame` as a
    /// `.heic`, or as a `.png` from the builds before that, and a 42-second duration, under the name
    /// without the server's prefix.
    func leaveThumbnailFromBeforeServerNames(for file: ListedFile, frame: Data, as pathExtension: String = "heic") throws {
        let base = unprefixedThumbnailBase(of: file)
        try FileManager.default.createDirectory(at: thumbnailCacheDirectory, withIntermediateDirectories: true)
        try frame.write(to: base.appendingPathExtension(pathExtension))
        try Data("42000".utf8).write(to: base.appendingPathExtension("dur"))
    }

    /// Where the world's wall time (`AppEnvironment.now`) starts; the test clock moves it on.
    nonisolated static let wallClockOrigin = Date(timeIntervalSince1970: 1_800_000_000)
    private var lifetime: Task<Void, Never>
    /// The open player, as the player view holds it. Observable, so `until` wakes when it arrives.
    var player: PlayerViewModel? { shownPlayer.player }
    private let shownPlayer = ShownPlayer()
    /// The player view's `.task`, which runs the player's session.
    private var playerSession: Task<Void, Never>?
    /// The `.task`s of the screens on display (see `mount`).
    private var mounted: [Task<Void, Never>] = []

    /// Launches the app the way a cold start does: `run()` and `bootstrap()`, as the app root's
    /// tasks call them. `signedIn` accounts and `savedSMB` servers (with their passwords) were saved
    /// by an earlier launch; `discovering` are the servers that answer a LAN discovery broadcast.
    /// `avPlayer` is what the device's AVPlayer plays. `savedSettings` are settings blobs an
    /// earlier build wrote, by key, and `savedDefaults` the user defaults it wrote. `savedRuns` are
    /// the diagnostics files earlier runs left, by file name.
    static func launch(
        signedIn accounts: [(server: FakeJellyfinServer, user: String)] = [],
        savedSMB: [(server: SMBServerData, password: String)] = [],
        savedWebDAV: [(server: WebDAVServerData, password: String)] = [],
        savedSettings: [String: Data] = [:],
        savedDefaults: [String: Any] = [:],
        discovering lanServers: [FakeJellyfinServer] = [],
        launchReveal: LaunchRevealCoverage = .home,
        avPlayer: AVPlayerSupport = .baseline,
        savedRuns: [String: String] = [:]
    ) async throws -> AppWorld {
        let storageDirectory = URL.temporaryDirectory.appending(path: "AppWorld-\(UUID().uuidString)", directoryHint: .isDirectory)
        let clock = TestClock()
        let origin = clock.now
        let lan = try ScriptedLAN(lanServers)
        let keychain = FakeKeychain()
        let nas = InMemorySMBServer(clock: clock)
        let bonjour = ScriptedBonjour()
        let engines = EngineLedger()
        let audioSession = RecordingAudioSession()
        let nowPlayings = NowPlayingLedger()
        let reachability = ScriptedReachability()
        let display = ScriptedDisplay(avPlayer: avPlayer)
        let diagnostics = ScriptedDiagnosticsHandoff()
        let defaults = InMemoryDefaults(savedDefaults)
        // The test clock's run, read as wall time: one time line across a relaunch.
        let now: @Sendable () -> Date = { Self.wallClockOrigin.addingTimeInterval(origin.duration(to: clock.now).fractionalSeconds) }
        let runs = storageDirectory.appending(path: "Caches/Diagnostics", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        try savedRuns.forEach { try Data($1.utf8).write(to: runs.appending(path: $0)) }
        let diagnosticsLog = DiagnosticsLog(
            directory: runs, exportDirectory: Self.temporaryDirectory(in: storageDirectory),
            defaults: defaults, clock: clock, now: now
        )
        diagnosticsLog.start()
        let environment = AppEnvironment(
            keychain: keychain,
            defaults: defaults,
            storageDirectory: storageDirectory,
            cachesDirectory: storageDirectory.appending(path: "Caches", directoryHint: .isDirectory),
            urlSessionConfiguration: StubHTTPTransport.configuration,
            clock: clock,
            now: now,
            reachability: reachability,
            capabilityProbe: display,
            lanBroadcaster: { _ in lan.broadcast() },
            audioSession: audioSession,
            smbConnections: nas.connections(),
            browseSMBServices: { bonjour.browse() },
            hdrEligibilityChanges: { display.eligibilityChanges },
            thumbnailer: MediaThumbnailer(),
            makePlaybackEngine: {
                let engine = engines.make()
                engine.landsSeeks = true
                return engine
            },
            makeNowPlaying: { nowPlayings.make() },
            clientName: "Parallax",
            deviceName: "Scenario Device",
            appVersion: "1.0",
            appBuild: "1",
            launchReveal: launchReveal,
            diagnosticsLog: diagnosticsLog,
            makeDiagnosticsHandoff: diagnostics.listener
        )

        savedSettings.forEach { environment.defaults.set($1, forKey: $0) }
        let earlierLaunch = AppModel(environment: environment)
        for account in accounts {
            try await earlierLaunch.services.serverStore.add(account.server.session(signedInAs: account.user))
        }
        for saved in savedSMB {
            try await earlierLaunch.services.serverStore.addFileServer(.smb(saved.server), password: saved.password)
        }
        for saved in savedWebDAV {
            try await earlierLaunch.services.serverStore.addFileServer(.webdav(saved.server), password: saved.password)
        }

        let world = AppWorld(
            environment: environment, servers: accounts.map(\.server) + lanServers, clock: clock,
            nas: nas, engines: engines,
            audioSession: audioSession, nowPlayings: nowPlayings, keychain: keychain,
            lan: lan, bonjour: bonjour,
            reachability: reachability, display: display, diagnostics: diagnostics,
            storageDirectory: storageDirectory
        )
        await world.app.bootstrap()
        return world
    }

    private init(
        environment: AppEnvironment, servers: [FakeJellyfinServer], clock: TestClock,
        nas: InMemorySMBServer,
        engines: EngineLedger, audioSession: RecordingAudioSession, nowPlayings: NowPlayingLedger, keychain: FakeKeychain,
        lan: ScriptedLAN, bonjour: ScriptedBonjour, reachability: ScriptedReachability, display: ScriptedDisplay,
        diagnostics: ScriptedDiagnosticsHandoff,
        storageDirectory: URL
    ) {
        let app = AppModel(environment: environment)
        self.app = app
        self.environment = environment
        self.servers = servers
        self.clock = clock
        self.nas = nas
        self.engines = engines
        self.audioSession = audioSession
        self.nowPlayings = nowPlayings
        self.keychain = keychain
        self.lan = lan
        self.bonjour = bonjour
        self.reachability = reachability
        self.display = display
        self.diagnostics = diagnostics
        self.storageDirectory = storageDirectory
        lifetime = Task { await app.run() }
    }

    /// Quits and cold-launches the app: a new `AppModel` on the same Keychain, defaults and disk. The
    /// world is one process, so the retained log stays on the run it started.
    func relaunch() async {
        lifetime.cancel()
        let app = AppModel(environment: environment)
        self.app = app
        lifetime = Task { await app.run() }
        await app.bootstrap()
    }

    /// Closes the app and waits for its app-lifetime flows to wind down.
    func quit() async {
        lifetime.cancel()
        await lifetime.value
    }

    deinit {
        lifetime.cancel()
        playerSession?.cancel()
        mounted.forEach { $0.cancel() }
        try? FileManager.default.removeItem(at: storageDirectory)
    }

    /// Waits for state the app reaches asynchronously, and ends the scenario at the caller's line
    /// when it never arrives: every later step would run against the wrong state. `condition` is
    /// re-read whenever an observable property it read changes, so it must read observable state;
    /// the deadline is only an anti-hang ceiling.
    func until(_ condition: @escaping @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let arrived = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask { await Self.firstHolds(condition) }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                return false
            }
            defer { group.cancelAll() }
            return try await group.next() ?? false
        }
        guard arrived else { throw StateNeverArrived(awaitedAt: sourceLocation) }
    }

    private static func firstHolds(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        var observed = Observations(condition).makeAsyncIterator()
        while let held = await observed.next() {
            if held { return true }
        }
        return false
    }

    /// `until`, for state behind an actor or in `UserDefaults`, which no observation reaches: it
    /// re-reads `condition` on a 20 ms tick.
    func until(_ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        guard try await Ceiling.poll(.seconds(5), until: condition) else {
            throw StateNeverArrived(awaitedAt: sourceLocation)
        }
    }

    struct StateNeverArrived: Error, CustomStringConvertible {
        let awaitedAt: SourceLocation
        var description: String {
            "the app never reached the state awaited at \(awaitedAt.fileName):\(awaitedAt.line)"
        }
    }

    // MARK: - Steps

    /// Waits until Home's feed and the library list are on screen. The app loads them by itself
    /// whenever the sources change; a scenario that changes them, or relaunches onto a cached feed,
    /// waits for its own visible difference instead, since this state also holds before the new
    /// pass lands.
    func openHome(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await until({
            self.app.isContentReady && !self.app.libraries.isResolving
                && self.app.home.map { home in
                    switch home.state {
                    case .loaded, .failed: true
                    case .idle, .loading: false
                    }
                } ?? true
        }, sourceLocation: sourceLocation)
    }

    /// Puts a screen on display: runs its `.task` until the world ends.
    func mount(_ task: @escaping @MainActor () async -> Void) {
        mounted.append(Task { await task() })
    }

    /// Opens `library` from the library list, as tapping its row does: the grid, not yet loaded.
    func openLibrary(_ library: String, on server: FakeJellyfinServer) async throws -> LibraryGridViewModel {
        try await openHome()
        let entry = try #require(app.libraries.groups.allEntries.first {
            $0.collection.name == library && $0.source.sourceID == .jellyfin(ServerID(rawValue: server.id))
        })
        return await app.libraryGrid(for: entry.collection, on: try await session(on: server))
    }

    /// The session for `server`, as the store holds it after sign-in.
    func session(on server: FakeJellyfinServer) async throws -> Session {
        try #require(await app.services.serverStore.sessions.first { $0.id.rawValue == server.id })
    }

    /// Puts one level of a file share on display, as `FileBrowseView` does, and waits for it to open.
    func openFileFolder(_ ref: FileServerRef, share: String, path: String = "") async -> FileBrowseViewModel {
        await openFileFolder(FileBrowsePath(ref: ref, share: share, path: path))
    }

    /// Puts the level at `path` on display, as a folder tap pushes it, and waits for it to open.
    func openFileFolder(_ path: FileBrowsePath) async -> FileBrowseViewModel {
        let level = app.makeFileBrowse(path)
        mount { await level.appear() }
        await level.open()
        return level
    }

    /// Lists one film with `contents` behind it on the share, with the files in `beside` next to
    /// it, and taps it, leaving the presenter holding its play request.
    func playSMBFilm(
        named name: String = "Heat.mp4", contents: Data = AppWorld.mp4Bytes, beside siblings: [String: Data] = [:],
        on ref: FileServerRef = AppWorld.smbRef
    ) async throws {
        let names = [name] + siblings.keys.sorted()
        nas.setFolder(
            names.map { FileEntry(name: $0, isDirectory: false, size: 1, modifiedAt: nil) }, share: "Media")
        nas.setContents(contents)
        siblings.forEach { nas.setContents($1, atPath: $0) }
        let folder = await openFileFolder(ref, share: "Media")
        try await until { !folder.isLoading }
        let title = String(name[..<(name.lastIndex(of: ".") ?? name.endIndex)])
        folder.play(try #require(folder.media.first { $0.displayTitle == title }))
    }

    /// Puts one film with `contents`, and the files in `beside` next to it, in `folder` on a WebDAV
    /// server, lists the folder and taps the film, leaving the presenter holding its play request.
    func playWebDAVFilm(
        named name: String = "Heat.mp4", contents: Data = AppWorld.mp4Bytes, beside siblings: [String: Data] = [:],
        on server: FakeWebDAVServer, ref: FileServerRef, folder: String = "Movies"
    ) async throws {
        server.addFile("\(folder)/\(name)", contents: contents)
        siblings.forEach { server.addFile("\(folder)/\($0)", contents: $1) }
        let level = await openFileFolder(ref, share: folder)
        try await until { !level.isLoading }
        let title = String(name[..<(name.lastIndex(of: ".") ?? name.endIndex)])
        level.play(try #require(level.media.first { $0.displayTitle == title }))
    }

    /// The files in the thumbnail cache.
    var thumbnailFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: thumbnailCacheDirectory.path)) ?? []).sorted()
    }

    // MARK: - Player

    /// The engine the player is driving: the last one the app built.
    var engine: FakePlaybackEngine { engines.live }

    /// Mounts the player for the presenter's request, as the root host does, lands its slide-in,
    /// and waits until the engine it built has been told to play. The host unmounts the player, ending its `.task`,
    /// once the presenter no longer shows that request, whoever dismissed it.
    @discardableResult
    func openPlayer(sourceLocation: SourceLocation = #_sourceLocation) async throws -> PlayerViewModel {
        let built = engines.count
        try mountPlayer(sourceLocation: sourceLocation)
        playerSlidesIn()
        try await until({ self.engines.count > built && self.engine.calls.contains("play") }, sourceLocation: sourceLocation)
        return try #require(player, sourceLocation: sourceLocation)
    }

    /// Mounts the player as `openPlayer` does and leaves its slide-in in flight, waiting until
    /// the engine it built has opened the stream and the player means to play it.
    @discardableResult
    func openPlayerMidSlide(sourceLocation: SourceLocation = #_sourceLocation) async throws -> PlayerViewModel {
        let built = engines.count
        try mountPlayer(sourceLocation: sourceLocation)
        try await until({ self.engines.count > built && self.player?.desiredPlaying == true }, sourceLocation: sourceLocation)
        return try #require(player, sourceLocation: sourceLocation)
    }

    /// Mounts the player and lands its slide-in as `openPlayer` does, for an open that never
    /// reaches an engine, and waits until it shows its error.
    @discardableResult
    func openPlayerToItsError(sourceLocation: SourceLocation = #_sourceLocation) async throws -> PlayerViewModel {
        try mountPlayer(sourceLocation: sourceLocation)
        playerSlidesIn()
        try await until({
            if case .failed = self.player?.phase { true } else { false }
        }, sourceLocation: sourceLocation)
        return try #require(player, sourceLocation: sourceLocation)
    }

    /// The host's slide-in for the presented player logically settles (video may start).
    func playerSlidesIn() {
        guard let request = app.playback.request else { return }
        app.playback.presentationSettled(for: request.id)
    }

    /// The host's slide-in spring finishes its tail (`criteria: .removed`), physically covering
    /// 100% of the screen beneath the player.
    func playerCoversScreen() {
        guard let request = app.playback.request else { return }
        app.playback.presentationCoveredScreen(for: request.id)
    }

    private func mountPlayer(sourceLocation: SourceLocation) throws {
        let request = try #require(app.playback.request, "nothing asked the player to open", sourceLocation: sourceLocation)
        let app = app
        let shownPlayer = shownPlayer
        let session = Task { await app.runPlayer(for: request) { shownPlayer.player = $0 } }
        playerSession = session
        mount {
            for await shown in Observations({ app.playback.request?.id == request.id }) where !shown {
                session.cancel()
                return
            }
        }
    }

    /// The engine opened the stream and knows how long it is.
    func streamIsReady(duration: Duration, tracks: TrackInventory = .empty, chapters: [Chapter] = []) async throws {
        engine.push(.ready(duration: .seconds(duration / .seconds(1)), tracks: tracks, chapters: chapters))
        try await engine.settle()
    }

    /// Frames are moving at `position` into a stream `duration` long.
    func streamPlays(at position: Duration, of duration: Duration) async throws {
        engine.push(.playing(position / .seconds(1), duration: .seconds(duration / .seconds(1))))
        try await engine.settle()
    }

    /// The engine fetches every video segment of the film it was handed, as AVPlayer does while
    /// it buffers. Only a film the app delivers through its bridge has segments.
    func engineFetchesTheWholeFilm(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await engineFetches(sourceLocation: sourceLocation) { $0[...] }
    }

    /// The engine fetches only the last video segment, as AVPlayer does after a seek to the
    /// end of a film it has buffered none of.
    func engineFetchesTheFilmsLastPart(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await engineFetches(sourceLocation: sourceLocation) { $0.suffix(1) }
    }

    private func engineFetches(
        sourceLocation: SourceLocation, _ wanted: ([Substring]) -> ArraySlice<Substring>
    ) async throws {
        let master = try #require(engine.loadedAssets.last?.url, sourceLocation: sourceLocation)
        let folder = master.deletingLastPathComponent()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let playlist = String(decoding: try await session.data(from: folder.appending(path: "v.m3u8")).0, as: UTF8.self)
        let segments = playlist.split(separator: "\n").filter { $0.hasSuffix(".m4s") }
        try #require(segments.count > 1, "\(playlist)", sourceLocation: sourceLocation)
        for segment in wanted(segments) { _ = try await session.data(from: folder.appending(path: String(segment))) }
    }

    /// The stream played to its end.
    func streamEnds() {
        engine.push(.ended)
    }

    /// The engine can't decode the stream it opened.
    func streamFailsToDecode() {
        engine.push(.failed(.assetNotPlayable))
    }

    /// Closes the player the way the Close chevron does, and waits for its session to end.
    func closePlayer() async {
        await dismissPlayer().value
    }

    /// Closes the player and lets its slide-out finish, so the next tap presents.
    func closePlayerAndSlideOut() async throws {
        await closePlayer()
        try await clock.waitForSleep(dueIn: .milliseconds(600))
        clock.advance(by: .milliseconds(600))
        try await until { !self.app.playback.isPlayerPresent }
    }

    /// Closes the player the way the Close chevron does, without waiting: the returned session
    /// ends once the player has stopped.
    func dismissPlayer() -> Task<Void, Never> {
        app.playback.dismiss()
        let session = playerSession ?? Task {}
        playerSession = nil
        shownPlayer.player = nil
        return session
    }

    /// The device moves to a display that plays `hdr`, and the system says HDR eligibility changed.
    /// Returns once the app has seen it.
    func connectDisplay(playing hdr: HDRSupport) async throws {
        display.connect(playing: hdr)
        try await until { await self.app.services.deviceProfileBuilder.build().hdr == hdr }
    }

    /// The network drops. Returns once the app has seen it.
    func goOffline() async throws {
        reachability.set(isSatisfied: false)
        try await until { !self.app.connectivity.isOnline }
    }

    /// The network returns. Returns once the app has seen it.
    func comeOnline() async throws {
        reachability.set(isSatisfied: true)
        try await until { self.app.connectivity.isOnline }
    }

    /// The network stays up and Low Data Mode turns on or off. Returns once the app has seen it.
    func lowDataMode(_ on: Bool) async throws {
        reachability.set(isSatisfied: true, isConstrained: on)
        try await until { await self.app.services.deviceProfileBuilder.build().maxBitrate == Self.bitrateCeiling(lowData: on) }
    }

    /// Simulates switching network interfaces (e.g. home Wi-Fi → cellular) while staying online.
    func switchNetworkInterface() {
        reachability.switchInterface()
    }

    /// The most the app asks a server to stream, on Low Data Mode or not.
    nonisolated static func bitrateCeiling(lowData: Bool) -> Bitrate {
        lowData ? DeviceProfileBuilder.lowDataBitrateCeiling : DeviceProfileBuilder.lanBitrateCeiling
    }

    /// The first activation of a cold launch, after the first screens are up.
    func settleLaunch() {
        app.lifecycle.update(.active)
    }

    /// The launch stage's first frame, as the overlay's appearance reports it.
    func showLaunchStage() {
        app.launchGate.beginStage()
    }

    /// The user leaves the app, as the app root forwards the scene phase.
    func background() {
        app.lifecycle.update(.inactive)
        app.lifecycle.update(.background)
    }

    /// The user comes back to the app.
    func foreground() {
        app.lifecycle.update(.inactive)
        app.lifecycle.update(.active)
    }

    /// `server` starts answering LAN discovery broadcasts.
    func lanServerComesUp(_ server: FakeJellyfinServer) throws {
        try lan.comeUp(server)
    }

    /// Exactly these servers answer a LAN discovery broadcast from now on.
    func lanServersAreNow(_ servers: [FakeJellyfinServer]) throws {
        try lan.become(servers)
    }

    /// Bonjour now sees exactly these SMB services on the network.
    func advertiseSMB(_ services: [SMBService]) {
        bonjour.advertise(services)
    }

    /// Bonjour now sees exactly these SMB servers, each named after its hostname.
    func advertiseSMB(_ serviceNames: [String]) {
        bonjour.advertise(serviceNames.map { SMBService(name: $0, target: .init(host: "\($0).local.", port: 445)) })
    }

    /// The Bonjour browser fails, as `NWBrowser` does when the network goes away, and ends its
    /// stream.
    func smbBrowseFails() {
        bonjour.fail()
    }

    /// How many Bonjour browses for SMB servers the device is running.
    var smbBrowses: Int { bonjour.running }

    /// How many Bonjour browses for SMB servers the device was ever asked to start.
    var smbBrowsesStarted: Int { bonjour.started }

    /// The Keychain lost the saved SMB server's password (a device migration, an access-group
    /// change). The account is `ServerStore`'s slot for that server.
    func loseSMBPassword(of ref: FileServerRef) {
        keychain.setAbsent(account: "token-\(ref.id.rawValue)")
    }

    /// The Keychain refuses to delete a server's saved secret (a locked device), so removing the
    /// server cannot take effect.
    func keychainRefusesToForget(_ id: ServerID) {
        keychain.setDeleteError(account: "token-\(id.rawValue)", error: CocoaError(.fileWriteNoPermission))
    }

    /// The Keychain refuses to save anything (a locked device), until `keychainAcceptsSaves()`.
    func keychainRefusesSaves() {
        keychain.setStoreError(CocoaError(.fileWriteNoPermission))
    }

    func keychainAcceptsSaves() {
        keychain.setStoreError(nil)
    }

    /// The Keychain is slow to unlock for the next read of `ref`'s password, until `keychainUnlocks()`.
    func keychainIsSlowToUnlock(for ref: FileServerRef) {
        keychainIsSlowToUnlock(for: ref.id)
    }

    /// The Keychain is slow to unlock for the next read of server `id`'s saved secret, until
    /// `keychainUnlocks()`.
    func keychainIsSlowToUnlock(for id: ServerID) {
        keychain.holdNextRead(account: "token-\(id.rawValue)")
    }

    func keychainUnlocks() {
        keychain.releaseHeldRead()
    }

    /// Whether a Keychain read is waiting for the unlock.
    var keychainIsUnlocking: Bool { keychain.isHoldingARead }

    /// How many times the saved file server's password has been read.
    func passwordReads(of ref: FileServerRef) -> Int {
        keychain.readCalls.filter { $0 == "token-\(ref.id.rawValue)" }.count
    }

    // MARK: - Readable state

    /// The file-server film positions on disk in seconds, by share and path, which a relaunch reads
    /// back.
    var savedFilmPositions: [String: Double] {
        let saved = environment.defaults.dictionary(forKey: "file.resume.v2") as? [String: [String: Double]] ?? [:]
        return Dictionary(saved.compactMap { key, entry in
            entry["pos"].map { (String(key.split(separator: "\n").last ?? ""), $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// The subtitle style on disk, which a relaunch reads back.
    var persistedSubtitleStyle: SubtitleStyle? {
        environment.defaults.data(forKey: SubtitlePreferences.key.name)
            .flatMap { try? JSONDecoder().decode(SubtitleStyle.self, from: $0) }
    }

    /// The Playback page's settings on disk, which a relaunch reads back.
    var persistedTrackSettings: TrackSettings? {
        environment.defaults.data(forKey: TrackPreferences.key.name)
            .flatMap { try? JSONDecoder().decode(TrackSettings.self, from: $0) }
    }

    struct SidebarSection: Equatable {
        let title: String
        let libraries: [String]
    }

    /// The library list's sections, titled as the sidebar titles them.
    var sidebar: [SidebarSection] {
        let groups = app.libraries.groups
        return groups.map { SidebarSection(title: groups.sectionTitle(for: $0), libraries: $0.entries.map(\.collection.name)) }
    }

    var continueWatching: [String] { app.home?.continueWatching.map(\.item.displayTitle) ?? [] }
    var nextUp: [String] { app.home?.nextUp.map(\.item.displayTitle) ?? [] }

    /// How far into `title` Continue Watching says the user is.
    func minutesWatched(_ title: String) -> Int? {
        app.home?.continueWatching.first { $0.item.displayTitle == title }
            .map { Int($0.item.userData.playbackPositionTicks / 600_000_000) }
    }

    struct PlayRequest: Equatable {
        let item: String
        let server: String
        let fromBeginning: Bool
        /// The saved position the player resumes from, when the request carries the loaded detail.
        var resumeMinutes: Int?
    }

    /// What the player was asked to open.
    var playRequest: PlayRequest? {
        switch app.playback.request?.target {
        case .detail(let detail, let session):
            guard case .movie(let movie) = detail else { return nil }
            return PlayRequest(
                item: movie.movie.id.rawValue,
                server: session.serverName,
                fromBeginning: false,
                resumeMinutes: Int(movie.movie.userData.playbackPositionTicks / 600_000_000)
            )
        case .itemID(let itemID, let session, let fromBeginning, _):
            return PlayRequest(item: itemID.rawValue, server: session.serverName, fromBeginning: fromBeginning)
        case .file, nil:
            return nil
        }
    }

    /// The SMB libraries the sidebar lists: one `host/share` per selected share, in saved order.
    func smbLibraries() async -> [String] {
        await app.services.serverStore.servers.flatMap { server -> [String] in
            guard case .smb(let data) = server.kind else { return [] }
            return data.shares.map { "\(data.host)/\($0)" }
        }
    }

    /// The WebDAV libraries the library list shows: one `host/folder` per picked folder.
    var webDAVLibraries: [String] {
        app.libraries.groups.flatMap { group -> [String] in
            guard case .fileServer(let ref) = group.source, case .webdav = ref.data else { return [] }
            return group.entries.map { "\(ref.data.host)/\($0.collection.name)" }
        }
    }

    struct ServerRow: Equatable {
        let name: String
        let signedIn: Bool
    }

    /// The Jellyfin rows Settings lists, in order.
    func serverRows() async -> [ServerRow] {
        let store = app.services.serverStore
        let live = Set(await store.sessions.map(\.id))
        return await store.servers.compactMap { server in
            guard case .jellyfin(let data) = server.kind else { return nil }
            return ServerRow(name: data.serverName, signedIn: live.contains(server.id))
        }
    }
}

/// Bonjour browsing the scenario drives: every browse starts from what is advertised, then follows
/// `advertise`.
private final class ScriptedBonjour: Sendable {
    private struct State {
        var advertised: [SMBService] = []
        var latest: AsyncStream<[SMBService]>.Continuation?
        var running = 0
        var started = 0
    }

    private let state = Mutex(State())

    /// How many browses are running on the network: started, and not yet ended by their consumer
    /// or by a failure.
    var running: Int { state.withLock { $0.running } }

    /// How many browses were ever started.
    var started: Int { state.withLock { $0.started } }

    func browse() -> AsyncStream<[SMBService]> {
        let (stream, continuation) = AsyncStream<[SMBService]>.makeStream()
        continuation.onTermination = { _ in self.state.withLock { $0.running -= 1 } }
        // Released outside the lock: a continuation's last release can finish its stream, which
        // runs the termination handler above.
        let replaced = state.withLock {
            defer { $0.latest = continuation }
            $0.running += 1
            $0.started += 1
            continuation.yield($0.advertised)
            return $0.latest
        }
        _ = replaced
        return stream
    }

    func advertise(_ services: [SMBService]) {
        state.withLock {
            $0.advertised = services
            _ = $0.latest?.yield(services)
        }
    }

    func fail() {
        let failing = state.withLock {
            defer { $0.latest = nil }
            return $0.latest
        }
        // Outside the lock: finishing runs the stream's termination handler, which takes it.
        failing?.finish()
    }
}

/// LAN discovery the scenario drives: each broadcast pass hears every server that is up by then.
private final class ScriptedLAN: Sendable {
    private let replies: Mutex<[Data]>

    init(_ servers: [FakeJellyfinServer]) throws {
        replies = Mutex(try servers.map(Self.reply))
    }

    func broadcast() -> [Data] {
        replies.withLock { $0 }
    }

    func become(_ servers: [FakeJellyfinServer]) throws {
        let answers = try servers.map(Self.reply)
        replies.withLock { $0 = answers }
    }

    func comeUp(_ server: FakeJellyfinServer) throws {
        let reply = try Self.reply(server)
        replies.withLock { $0.append(reply) }
    }

    private static func reply(_ server: FakeJellyfinServer) throws -> Data {
        try JSONEncoder().encode(["Address": server.url.absoluteString, "Id": server.id, "Name": server.name])
    }
}

/// Reachability the scenario drives: every subscription starts from the current state, then follows
/// `set`.
private final class ScriptedReachability: ReachabilityMonitoring, Sendable {
    private struct State {
        var path = ReachabilityState(isSatisfied: true, isConstrained: false)
        var latest: AsyncStream<ReachabilityState>.Continuation?
    }

    private let state = Mutex(State())

    var pathUpdates: AsyncStream<ReachabilityState> {
        let (stream, continuation) = AsyncStream<ReachabilityState>.makeStream()
        state.withLock {
            $0.latest = continuation
            continuation.yield($0.path)
        }
        return stream
    }

    /// A path that is up or down, and on Low Data Mode or not. An unsatisfied path reports whatever
    /// constraint it is given, as the system's does.
    func set(isSatisfied: Bool, isConstrained: Bool = false) {
        state.withLock {
            $0.path = ReachabilityState(
                isSatisfied: isSatisfied,
                isConstrained: isConstrained,
                interfaceGeneration: $0.path.interfaceGeneration
            )
            _ = $0.latest?.yield($0.path)
        }
    }

    /// Bumps `interfaceGeneration` while keeping `isSatisfied` and `isConstrained` unchanged.
    func switchInterface() {
        state.withLock {
            $0.path = ReachabilityState(
                isSatisfied: $0.path.isSatisfied,
                isConstrained: $0.path.isConstrained,
                interfaceGeneration: $0.path.interfaceGeneration + 1
            )
            _ = $0.latest?.yield($0.path)
        }
    }
}

private final class ScriptedDisplay: CapabilityProbe, Sendable {
    private struct State {
        var hdr: HDRSupport = .none
        var probes = 0
        var latest: AsyncStream<Void>.Continuation?
    }

    private let state = Mutex(State())
    private let avPlayer: AVPlayerSupport

    init(avPlayer: AVPlayerSupport) {
        self.avPlayer = avPlayer
    }

    var probeCount: Int { state.withLock { $0.probes } }

    func hdrSupport() -> HDRSupport { state.withLock { $0.hdr } }

    func avPlayerSupport() -> AVPlayerSupport {
        state.withLock { $0.probes += 1 }
        return avPlayer
    }

    var eligibilityChanges: AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        state.withLock { $0.latest = continuation }
        return stream
    }

    func connect(playing hdr: HDRSupport) {
        state.withLock {
            $0.hdr = hdr
            _ = $0.latest?.yield()
        }
    }
}

/// An audio session that records every activation and deactivation, in order.
final class RecordingAudioSession: AudioSessionControlling {
    enum Call: Equatable { case activate, deactivate }

    private let log = Mutex<[Call]>([])

    var calls: [Call] { log.withLock { $0 } }

    /// Armed, parks every `activate()` until opened; the call is logged once it lands.
    let activation = ResolveGate()
    /// Armed, parks every `deactivate()` until opened; the call is logged once it lands.
    let deactivation = ResolveGate()
    private let refuses = Mutex(false)

    /// From now on the system refuses to activate the session, as it does while a call holds it.
    func refuseActivation() { refuses.withLock { $0 = true } }

    func activate() async throws {
        await activation.wait()
        if refuses.withLock({ $0 }) { throw NSError(domain: NSOSStatusErrorDomain, code: -50) }
        log.withLock { $0.append(.activate) }
    }
    func deactivate() async {
        await deactivation.wait()
        log.withLock { $0.append(.deactivate) }
    }
}

/// The diagnostics handoff's network listener, as the scenario drives it: a listener binds once it
/// passes `binding`, whether or not it was stopped first. The gate starts open.
final class ScriptedDiagnosticsHandoff: Sendable {
    let binding = AsyncGate()
    /// Opens once a bound listener is stopped.
    private let stopped = AsyncGate(open: false)
    private let listening = Mutex(false)
    private let served = Mutex<[DiagnosticsExportFile]>([])

    /// Whether a handoff listener is bound to the network.
    var isListening: Bool { listening.withLock { $0 } }
    /// Every export a listener was built to serve, in order.
    var exports: [DiagnosticsExportFile] { served.withLock { $0 } }

    var listener: @Sendable (DiagnosticsExportFile) -> any DiagnosticsHandoffServing {
        { export in
            self.served.withLock { $0.append(export) }
            return Listener(handoff: self)
        }
    }

    /// The bound listener dies, as one does when the device leaves the network.
    func loseNetwork() async {
        listen(false)
        await stopped.open()
    }

    fileprivate func listen(_ on: Bool) {
        listening.withLock { $0 = on }
    }

    private struct Listener: DiagnosticsHandoffServing {
        let handoff: ScriptedDiagnosticsHandoff

        func start() async throws -> DiagnosticsHandoffServer.Endpoint {
            await handoff.binding.pass()
            handoff.listen(true)
            return DiagnosticsHandoffServer.Endpoint(url: URL(filePath: "/handoff"), hostAndPort: "phone.local:1/token")
        }
        func waitUntilStopped() async { await handoff.stopped.pass() }
        func stop() async {
            handoff.listen(false)
            await handoff.stopped.open()
        }
    }
}

extension AppWorld {
    nonisolated static let smbServer = SMBServerData(host: "nas.local", username: "ana", domain: "WORKGROUP", shares: ["Media"])
    nonisolated static let smbRef = makeSMBRef(smbServer)

    /// A saved WebDAV server's ref, under the id the store files it by.
    nonisolated static func webDAVRef(_ data: WebDAVServerData) -> FileServerRef {
        FileServerRef(id: ServerStore.webDAVServerID(address: data.address), data: .webdav(data))
    }
    nonisolated static let mkvBytes = Data([0x1A, 0x45, 0xDF, 0xA3] + Array(repeating: 0, count: 60))
    /// An 11-second h264/aac MKV with a picture to grab.
    nonisolated static func film() throws -> Data {
        try Data(contentsOf: try #require(Bundle.module.url(forResource: "Fixtures/text-subtitles-short", withExtension: "mkv")))
    }
    nonisolated static let filmLength = Duration.seconds(11)
    /// A complete h264/aac MP4: the shape AVPlayer plays directly.
    nonisolated static let mp4Bytes = ISOBMFFFixtures.mp4(traks: [
        ISOBMFFFixtures.trak(stsdEntries: ["avc1"], handler: "vide"),
        ISOBMFFFixtures.trak(stsdEntries: ["mp4a"], handler: "soun"),
    ])
}
