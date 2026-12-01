import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

/// What only the fake does: the scripting a store-layer case uses to stand in for a keychain that
/// faults or loses an item, and the call records it asserts on. What it shares with the real
/// keychain is `KeychainContractTests`.
@Suite("FakeKeychain scripting")
struct FakeKeychainTests {
    private struct Token: Codable, Equatable, Sendable {
        let access: String
        let refresh: String
    }

    private let key = KeychainKey<Token>(account: "server-1")
    private let token = Token(access: "a", refresh: "b")

    @Test("an account scripted absent reads nil over a stored value")
    func explicitAbsence() async throws {
        let keychain = FakeKeychain()
        try await keychain.store(token, for: key)
        keychain.setAbsent(account: key.account)

        let read = try await keychain.read(key)
        #expect(read == nil)
    }

    /// The distinction the store layer depends on: a read FAULT (locked device, missing
    /// entitlement) must throw rather than reading as an absence, so callers never prune a
    /// persisted record on the strength of a failed read.
    @Test("a scripted read fault throws instead of reading as absent")
    func readFaultThrows() async {
        struct ReadFault: Error {}
        let keychain = FakeKeychain()
        keychain.setReadError(account: key.account, error: ReadFault())

        await #expect(throws: ReadFault.self) {
            _ = try await keychain.read(key)
        }
    }

    @Test("a scripted store fault throws and keeps the value stored before it, until it is lifted")
    func storeFaultThrows() async throws {
        struct StoreFault: Error {}
        let keychain = FakeKeychain()
        try await keychain.store(token, for: key)
        keychain.setStoreError(StoreFault())

        await #expect(throws: StoreFault.self) {
            try await keychain.store(Token(access: "c", refresh: "d"), for: key)
        }
        #expect(try await keychain.read(key) == token)

        keychain.setStoreError(nil)
        try await keychain.store(Token(access: "c", refresh: "d"), for: key)
        #expect(try await keychain.read(key) == Token(access: "c", refresh: "d"))
    }

    @Test("a seeded value reads back like a stored one and is not recorded as a store")
    func seededValueMatchesStored() async throws {
        let keychain = FakeKeychain()
        try keychain.setValue(token, for: key)

        let read = try await keychain.read(key)
        #expect(read == token)
        #expect(keychain.storeCalls.isEmpty)
    }

    @Test("every store and delete is recorded by account, in order")
    func callsAreRecorded() async throws {
        let keychain = FakeKeychain()
        let other = KeychainKey<Token>(account: "server-2")
        try await keychain.store(token, for: key)
        try await keychain.store(token, for: other)
        try await keychain.store(token, for: key)
        try await keychain.delete(other)

        #expect(keychain.storeCalls == [key.account, other.account, key.account])
        #expect(keychain.deleteCalls == [other.account])
    }
}
