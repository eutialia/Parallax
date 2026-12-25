import Observation
import ParallaxCore

/// One value of the `SettingsStore`, held where a view can observe it: a change shows at once and
/// is written behind it.
@MainActor
@Observable
final class StoredSetting<Value: Codable & Sendable & Equatable> {
    private let key: SettingKey<Value>
    private let store: SettingsStore
    private(set) var value: Value
    /// A change made while the saved value is still loading wins over it.
    private var didEdit = false
    /// Each write waits for the one before it, so the last change is the one kept.
    private var writeChain: Task<Void, Never>?

    init(_ key: SettingKey<Value>, in store: SettingsStore) {
        self.key = key
        self.store = store
        value = key.defaultValue
        Task { await load() }
    }

    private func load() async {
        let saved = await store.value(for: key)
        if !didEdit { value = saved }
    }

    func update(_ newValue: Value) {
        guard newValue != value else { return }
        didEdit = true
        value = newValue
        let previous = writeChain
        writeChain = Task { [store, key] in
            await previous?.value
            try? await store.set(newValue, for: key)
        }
    }
}
