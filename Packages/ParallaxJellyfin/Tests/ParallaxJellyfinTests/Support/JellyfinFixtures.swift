import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing
import ParallaxJellyfin

/// The one place this target builds sessions, device identities and `ServerStore` scaffolding, so
/// no two suites drift apart in what they start from.
enum JellyfinFixtures {

    // MARK: - Sessions & identity

    static func session(
        id: String = "s1",
        token: String = "tok-1",
        serverURL: URL? = nil,
        serverName: String? = nil,
        userID: String? = nil,
        userName: String = "alice"
    ) -> Session {
        Session(
            id: ServerID(rawValue: id),
            data: jellyfinData(
                id: id,
                serverURL: serverURL,
                serverName: serverName,
                userID: userID,
                userName: userName
            ),
            accessToken: token
        )
    }

    static func jellyfinData(
        id: String = "s1",
        serverURL: URL? = nil,
        serverName: String? = nil,
        userID: String? = nil,
        userName: String = "alice"
    ) -> JellyfinServerData {
        JellyfinServerData(
            serverURL: serverURL ?? URL(string: "https://\(id).example.com")!,
            serverName: serverName ?? "Server \(id)",
            user: UserSnapshot(id: userID ?? "u-\(id)", name: userName, serverLastUpdatedAt: nil)
        )
    }

    static func identity(
        client: String = "Parallax",
        deviceName: String = "Tester",
        deviceID: String = "dev-1",
        version: String = "1.0"
    ) -> DeviceIdentity {
        DeviceIdentity(client: client, deviceName: deviceName, deviceID: deviceID, version: version)
    }

    static func smbData(
        host: String = "nas.local",
        username: String = "alice",
        domain: String = "WORKGROUP",
        shares: [String] = ["Media", "Backups"]
    ) -> SMBServerData {
        SMBServerData(host: host, username: username, domain: domain, shares: shares)
    }

    // MARK: - Keychain

    /// The secret slot for a server, typed in full: every installed user's tokens and passwords
    /// live under this account, so a renamed slot must fail here rather than strand them.
    static func tokenKey(for id: ServerID) -> KeychainKey<String> {
        KeychainKey<String>(account: "token-\(id.rawValue)")
    }

    static func tokenKey(forRawID id: String) -> KeychainKey<String> {
        tokenKey(for: ServerID(rawValue: id))
    }

    // MARK: - UserDefaults / ServerStore scaffolding

    /// A settings store on empty defaults, returned with them so a test can seed raw bytes or
    /// read them back as the next launch would.
    static func settingsStore() -> (settings: SettingsStore, defaults: UserDefaults) {
        nonisolated(unsafe) let defaults = InMemoryDefaults()
        return (SettingsStore(defaults: defaults), defaults)
    }

    struct StoreHarness {
        let store: ServerStore
        let settings: SettingsStore
        let keychain: FakeKeychain
        let defaults: UserDefaults
    }

    /// Rooted at a path nothing creates: `ServerStore` only ever deletes from its snapshot cache.
    static func scratchSnapshots() -> SnapshotStore {
        SnapshotStore(container: URL.temporaryDirectory.appending(
            path: "scratch-snapshots-\(UUID().uuidString)", directoryHint: .isDirectory
        ))
    }

    static func serverStore(snapshots: SnapshotStore = scratchSnapshots()) -> StoreHarness {
        let (settings, defaults) = settingsStore()
        let keychain = FakeKeychain()
        return StoreHarness(
            store: ServerStore(settings: settings, keychain: keychain, snapshots: snapshots),
            settings: settings,
            keychain: keychain,
            defaults: defaults
        )
    }

    /// Typed in full on purpose: seeding through `ServerStore.persistedServersKey` would let a key
    /// rename pass, and the key is where every shipped install's server list lives.
    static let persistedServersKeyName = "ParallaxJellyfin.persistedSessions"

    /// Writes `bytes` under the literal persisted-servers key, so `load()` reads what a shipped
    /// build would have written.
    static func seedPersistedBytes(_ bytes: Data, into defaults: UserDefaults) {
        defaults.set(bytes, forKey: persistedServersKeyName)
    }

    static func seedPersistedServers(_ servers: [PersistedServer], into defaults: UserDefaults) throws {
        seedPersistedBytes(try JSONEncoder().encode(servers), into: defaults)
    }

    static func rawPersistedBytes(in defaults: UserDefaults) -> Data? {
        defaults.data(forKey: persistedServersKeyName)
    }

    /// Re-reads the persisted array through a FRESH `SettingsStore`, i.e. what the next launch sees.
    static func rereadPersistedServers(in defaults: UserDefaults) async throws -> [PersistedServer]? {
        nonisolated(unsafe) let defaults = defaults
        let settings = SettingsStore(defaults: defaults)
        return try await settings.tryValue(for: SettingKey<[PersistedServer]>(name: persistedServersKeyName, defaultValue: []))
    }

}

/// Names the memoization contract every per-server store shares: same key → same instance,
/// distinct key → distinct instance, rotated token → rebuilt instance.
func verifyMemoization<Value: AnyObject>(
    make: (Session) async -> Value,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    let first = await make(JellyfinFixtures.session(id: "a", token: "tok-a"))
    let again = await make(JellyfinFixtures.session(id: "a", token: "tok-a"))
    #expect(first === again, "the same server + token must reuse one instance", sourceLocation: sourceLocation)

    let otherServer = await make(JellyfinFixtures.session(id: "b", token: "tok-a"))
    #expect(first !== otherServer, "a different server must get its own instance", sourceLocation: sourceLocation)

    let rotated = await make(JellyfinFixtures.session(id: "a", token: "tok-rotated"))
    #expect(first !== rotated, "a rotated token must rebuild the instance", sourceLocation: sourceLocation)
}
