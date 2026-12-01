import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Security
import Testing

/// One contract, held by the real keychain and by the `FakeKeychain` every store-layer suite runs
/// on, so a drift between them fails here instead of as a mystery in an unrelated suite. The real
/// side runs only on a host with the keychain entitlement.
@Suite("What a keychain gives back")
struct KeychainContractTests {
    private struct Token: Codable, Equatable, Sendable {
        let access: String
        let refresh: String
    }

    /// A second store must update rather than fail on a duplicate: every credential rotation
    /// writes over an existing account. Accounts are independent: the multi-server store relies
    /// on deleting one leaving the rest.
    @Test("over any run of stores and deletes across accounts, a fake keychain read gives the last value stored there since its last delete, and nil otherwise")
    func fakeReadsGiveTheLastStore() async throws {
        try await Self.readsGiveTheLastStore(FakeKeychain())
    }

    @Test(
        "the real keychain gives back the same reads over the same run",
        .enabled(if: KeychainEntitlementProbe.hasKeychainAccess, "test host lacks the keychain entitlement (errSecMissingEntitlement)")
    )
    func realReadsGiveTheLastStore() async throws {
        try await Self.readsGiveTheLastStore(Keychain(service: "com.lhdev.parallax.tests"))
    }

    private static func readsGiveTheLastStore(_ keychain: any KeychainStoring) async throws {
        let run = UUID().uuidString
        let accounts = (0..<3).map { "contract-\(run)-\($0)" }
        let tokens = accounts.map { KeychainKey<Token>(account: $0) }
        let names = accounts.map { KeychainKey<String>(account: "\($0)-name") }
        func cleanUp() async {
            for key in tokens { try? await keychain.delete(key) }
            for key in names { try? await keychain.delete(key) }
        }
        do {
            try await Self.run(keychain, accounts: accounts, tokens: tokens, names: names)
        } catch {
            await cleanUp()
            throw error
        }
        await cleanUp()
    }

    private static func run(
        _ keychain: any KeychainStoring, accounts: [String], tokens: [KeychainKey<Token>], names: [KeychainKey<String>]
    ) async throws {
        var random = SeededGenerator(seed: 0xC4A1)
        var model: [String: Token] = [:]
        var nameModel: [String: String] = [:]
        for step in 0..<40 {
            let which = Int.random(in: 0..<accounts.count, using: &random)
            switch Int.random(in: 0..<4, using: &random) {
            case 0, 1:
                let token = Token(access: "a\(step)", refresh: Gen.pick(["r", "", "ü\(step)"], &random))
                try await keychain.store(token, for: tokens[which])
                model[accounts[which]] = token
            case 2:
                try await keychain.delete(tokens[which])
                model[accounts[which]] = nil
            default:
                let name = "n\(step)"
                try await keychain.store(name, for: names[which])
                nameModel[accounts[which]] = name
            }
            for (index, account) in accounts.enumerated() {
                #expect(try await keychain.read(tokens[index]) == model[account], "step \(step), \(account)")
                #expect(try await keychain.read(names[index]) == nameModel[account], "step \(step), \(account)")
            }
        }
    }
}

/// What an unentitled host sees. The login keychain would accept these writes, so a store that
/// succeeds here is a store into the developer's own keychain.
@Suite(
    "Keychain without the entitlement",
    .enabled(if: !KeychainEntitlementProbe.hasKeychainAccess, "this host is entitled")
)
struct UnentitledKeychainTests {
    @Test("storing fails with the missing-entitlement status instead of writing the login keychain")
    func storeDoesNotFallBackToTheLoginKeychain() async {
        let keychain = Keychain(service: "com.lhdev.parallax.tests")
        let key = KeychainKey<String>(account: "unentitled-\(UUID().uuidString)")
        do {
            try await keychain.store("secret", for: key)
            try? await keychain.delete(key)
            Issue.record("the store succeeded on a host without the keychain entitlement")
        } catch let Keychain.KeychainError.unexpectedStatus(status) {
            #expect(status == errSecMissingEntitlement)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }
}
