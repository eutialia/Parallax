import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Synchronization

/// ParallaxJellyfin as ParallaxFeatures builds it (`AppServices.init`): one settings store, one
/// keychain, one device identity, and the real stores and factories over them. Only the edges are
/// faked: the server, the clock, the keychain and the defaults.
struct JellyfinStack: Sendable {
    let clock: TestClock
    let keychain: FakeKeychain
    /// Thread-safe, as `UserDefaults` is; the SDK doesn't mark it Sendable.
    nonisolated(unsafe) let defaults: UserDefaults
    let settings: SettingsStore
    let serverStore: ServerStore
    let identity: DeviceIdentityProvider
    let clientFactory: DefaultJellyfinClientFactory
    let sessions: SessionManager
    let libraries: LibraryRepositoryStore
    let playback: PlaybackInfoServiceStore
    let images: ImagePipelineFactory
    private let rejectedSessions: Rejections

    init(
        transport: URLSessionConfiguration = StubHTTPTransport.configuration,
        clock: TestClock = TestClock(),
        keychain: FakeKeychain = FakeKeychain(),
        defaults: UserDefaults = InMemoryDefaults()
    ) {
        let rejected = Rejections()
        nonisolated(unsafe) let defaults = defaults
        let settings = SettingsStore(defaults: defaults)
        let identity = DeviceIdentityProvider(client: "Parallax", deviceName: "Test Device", version: "1.0", settings: settings)
        let onTokenRejected: @Sendable (Session) -> Void = { session in rejected.record(session) }
        self.clock = clock
        self.keychain = keychain
        self.defaults = defaults
        self.settings = settings
        self.identity = identity
        self.rejectedSessions = rejected
        serverStore = ServerStore(
            settings: settings,
            keychain: keychain,
            snapshots: SnapshotStore(container: URL.temporaryDirectory.appending(
                path: "jellyfin-stack-\(UUID().uuidString)", directoryHint: .isDirectory
            ))
        )
        clientFactory = DefaultJellyfinClientFactory(identityProvider: identity, sessionConfiguration: transport, clock: clock)
        sessions = SessionManager(serverStore: serverStore, factory: clientFactory)
        libraries = LibraryRepositoryStore(clientFactory: DefaultJellyfinLibraryClientFactory(
            identityProvider: identity, onTokenRejected: onTokenRejected, sessionConfiguration: transport
        ))
        playback = PlaybackInfoServiceStore(
            clientFactory: DefaultJellyfinPlaybackClientFactory(
                identityProvider: identity, onTokenRejected: onTokenRejected, sessionConfiguration: transport
            ),
            clock: clock
        )
        images = ImagePipelineFactory(
            identityProvider: identity,
            sessionConfiguration: transport,
            cacheDirectory: URL.temporaryDirectory.appending(path: "jellyfin-images-\(UUID().uuidString)")
        )
    }

    /// Every session a server rejected the token of, in the order the rejections arrived.
    var rejected: [Session] { rejectedSessions.sessions }

    /// The same install launched again: the same defaults and keychain, a fresh process.
    func relaunched() -> JellyfinStack {
        JellyfinStack(clock: clock, keychain: keychain, defaults: defaults)
    }

    func signIn(to server: FakeJellyfinServer, as username: String, password: String = "") async throws -> Session {
        try await sessions.signIn(server: server.url, username: username, password: password)
    }

    func library(_ session: Session) async -> LibraryRepository {
        await libraries.repository(for: session)
    }

    func player(_ session: Session) async -> PlaybackInfoService {
        await playback.service(for: session)
    }

    /// The device id every request of this install presents.
    var deviceID: String {
        get async { await identity.current().deviceID }
    }
}

extension DeviceCapabilities {
    /// What an iPhone direct-plays: MP4 and HLS with H.264, HEVC and AAC.
    static let phone = DeviceCapabilities(
        avPlayer: AVPlayerSupport(containers: [.mp4, .mov, .hls], videoCodecs: [.h264, .hevc], audioCodecs: [.aac, .ac3, .eac3]),
        hdr: .none,
        maxResolution: .uhd4K,
        maxBitrate: .megabits(120),
        preferredSubtitleFormats: [.vtt, .srt]
    )
}

extension LibraryRepository {
    /// The first page of `name`'s library, by title.
    func titles(in library: MediaCollection, sort: ItemSort = ItemSort(field: .title, direction: .ascending)) async throws -> [String] {
        try await items(in: .collection(library.id), filter: ItemFilter(), sort: sort, cursor: nil).items.map(\.displayTitle)
    }

    func collection(named name: String) async throws -> MediaCollection {
        guard let collection = try await collections().first(where: { $0.name == name }) else {
            throw MissingFixture(description: "no library named \(name)")
        }
        return collection
    }

    /// The item titled `title` in the library `library`.
    func item(_ title: String, in library: String) async throws -> Item {
        let collection = try await collection(named: library)
        let page = try await items(in: .collection(collection.id), filter: ItemFilter(), sort: ItemSort(field: .title, direction: .ascending), cursor: nil)
        guard let item = page.items.first(where: { $0.displayTitle == title }) else {
            throw MissingFixture(description: "no \(title) in \(library)")
        }
        return item
    }
}

/// The sessions a server rejected, across the factories' `@Sendable` sink.
final class Rejections: Sendable {
    private let recorded = Mutex<[Session]>([])
    var sessions: [Session] { recorded.withLock { $0 } }
    func record(_ session: Session) { recorded.withLock { $0.append(session) } }
}

struct MissingFixture: Error, CustomStringConvertible {
    let description: String
}
