import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

/// The store over its one edge, user defaults, fresh for each case.
@Suite("What a saved setting reads back as")
struct SettingsStoreProperties {
    private struct Profile: Codable, Equatable, Sendable {
        let bar: Int
        let baz: String
    }

    /// An older build's shape: the newer one requires a field this one never wrote.
    private struct NewerProfile: Codable, Equatable, Sendable {
        let bar: Int
        let baz: String
        let required: String
    }

    private struct PartialProfile: Decodable, Equatable { let baz: String }

    /// Encoding a non-finite Double throws, as JSONEncoder does by default.
    private struct Unencodable: Codable, Sendable { let value: Double }

    private func withStore(
        _ body: (SettingsStore, _ defaults: UserDefaults) async throws -> Void
    ) async throws {
        let defaults = InMemoryDefaults()
        try await body(SettingsStore(defaults: defaults), defaults)
    }

    @Test("a saved value reads back as itself through every read, and a key never saved reads its default or nothing")
    func roundTrip() async throws {
        try await withStore { store, _ in
            var random = SeededGenerator(seed: 0x5E77)
            for run in 0..<60 {
                let number = Int.random(in: .min ... .max, using: &random)
                let text = Gen.pick(["", "override", "千と千尋", "a\"b\\c", String(repeating: "x", count: 500)], &random)
                let profile = Profile(bar: number, baz: text)
                let intKey = SettingKey(name: "int.\(run)", defaultValue: -1)
                let profileKey = SettingKey(name: "profile.\(run)", defaultValue: Profile(bar: 0, baz: ""))
                let unset = SettingKey(name: "unset.\(run)", defaultValue: Profile(bar: run, baz: "default"))

                try await store.set(number, for: intKey)
                if Bool.random(using: &random) { try await store.set(Profile(bar: 0, baz: "earlier"), for: profileKey) }
                try await store.set(profile, for: profileKey)

                #expect(await store.value(for: intKey) == number)
                #expect(try await store.tryValue(for: profileKey) == profile)
                #expect(await store.value(for: profileKey) == profile)
                #expect(await store.decode(Profile.self, for: profileKey) == profile)
                #expect(await store.decode(PartialProfile.self, for: profileKey) == PartialProfile(baz: text))
                #expect(await store.value(for: unset) == unset.defaultValue)
                #expect(try await store.tryValue(for: unset) == nil)
                #expect(await store.decode(Profile.self, for: unset) == nil)
            }
        }
    }

    /// `value(for:)` swallows a value it can't read, so a migrated or corrupt preference can't
    /// crash launch. `tryValue` is loud, because ServerStore would rather refuse to touch saved
    /// servers than overwrite them with a default.
    @Test("a value saved in another shape, or bytes that aren't one, read as the default, fail loudly, or decode to nothing")
    func unreadableValues() async throws {
        try await withStore { store, defaults in
            var random = SeededGenerator(seed: 0xBAD5)
            for run in 0..<40 {
                let name = "shape.\(run)"
                let key = SettingKey(name: name, defaultValue: NewerProfile(bar: -1, baz: "", required: "default"))
                switch run % 3 {
                case 0: try await store.set(Profile(bar: run, baz: "older"), for: SettingKey(name: name, defaultValue: Profile(bar: 0, baz: "")))
                case 1: defaults.set(Data((0..<Int.random(in: 0...64, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) }), forKey: name)
                default: try await store.set([run, run], for: SettingKey(name: name, defaultValue: [Int]()))
                }
                #expect(await store.value(for: key) == key.defaultValue)
                #expect(await store.decode(NewerProfile.self, for: key) == nil)
                await #expect(throws: SettingsStore.SettingsError.self) { _ = try await store.tryValue(for: key) }
            }
        }
    }

    @Test("a value that can't be encoded is refused, and the value saved before it stays")
    func unencodableIsRefused() async throws {
        try await withStore { store, _ in
            let key = SettingKey(name: "unencodable", defaultValue: Unencodable(value: 0))
            try await store.set(Unencodable(value: 2.5), for: key)
            for value in [Double.infinity, -.infinity, .nan] {
                await #expect(throws: SettingsStore.SettingsError.self) { try await store.set(Unencodable(value: value), for: key) }
                #expect(await store.value(for: key).value == 2.5)
            }
        }
    }
}
