import Foundation
import Parallax
import ParallaxCore
import ParallaxFeatures
import Security
import Testing

/// The keychain `AppEnvironment.live()` hands ParallaxFeatures, on the simulator's real one.
/// SwiftPM test hosts are unentitled, so this app-hosted run is where `SecItemUpdate` and its
/// add fallback execute.
@Suite("The live keychain", .enabled("the test host is entitled to the keychain") { await hostReachesKeychain() })
@MainActor
struct LiveKeychainTests {
    @Test("a secret written twice reads back as the second, from the next launch too, and is gone once deleted")
    func storesOverwritesAndDeletes() async throws {
        let key = KeychainKey<String>(account: "live-keychain-\(UUID().uuidString)")
        let keychain = AppEnvironment.live().keychain

        try await keychain.store("first", for: key)
        try await keychain.store("second", for: key)
        #expect(try await keychain.read(key) == "second")

        let nextLaunch = AppEnvironment.live().keychain
        #expect(try await nextLaunch.read(key) == "second")

        try await keychain.delete(key)
        #expect(try await nextLaunch.read(key) == nil)
    }
}

/// Only the missing entitlement skips: any other keychain error lets the case run and fail on it.
private func hostReachesKeychain() async -> Bool {
    let keychain = await MainActor.run { AppEnvironment.live().keychain }
    do {
        _ = try await keychain.read(KeychainKey<String>(account: "entitlement-probe"))
        return true
    } catch Keychain.KeychainError.unexpectedStatus(errSecMissingEntitlement) {
        return false
    } catch {
        return true
    }
}
