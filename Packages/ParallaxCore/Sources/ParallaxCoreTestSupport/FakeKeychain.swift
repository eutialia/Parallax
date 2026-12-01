import Foundation
import ParallaxCore

/// In-memory `KeychainStoring` fake with programmable per-account behavior, so
/// store-layer tests are deterministic on every runtime (no entitlement, so no
/// `errSecMissingEntitlement -34018`). Behavior is keyed by the account string
/// of `KeychainKey<Value>`. Values round-trip through the same JSON path the
/// real `Keychain` uses, keeping the fake type-faithful across the generic
/// `Value` while staying a single store.
public final class FakeKeychain: KeychainStoring, @unchecked Sendable {
    /// What a `read` for a given account should do.
    enum ReadBehavior {
        /// Return a decoded value (encoded from `Value` at configure time).
        case value(Data)
        /// Return nil — the token is CONFIRMED absent (prune-eligible).
        case absent
        /// Throw — a Keychain read ERROR (locked device / missing entitlement),
        /// which must NOT prune the persisted record.
        case error(Error)
    }

    private let lock = NSLock()
    private var behaviors: [String: ReadBehavior] = [:]
    private var deleteErrors: [String: Error] = [:]
    private var storeError: Error?
    private var _storeCalls: [String] = []
    private var _deleteCalls: [String] = []
    private var _readCalls: [String] = []
    private var heldAccount: String?
    private var heldRead: CheckedContinuation<Void, Never>?

    // Call records for assertions. Lock-guarded so an assertion can race an
    // in-flight call without undefined behavior.
    public var storeCalls: [String] { lock.withLock { _storeCalls } }
    public var deleteCalls: [String] { lock.withLock { _deleteCalls } }
    /// The account of every read, in order.
    public var readCalls: [String] { lock.withLock { _readCalls } }
    /// Whether a read is parked by `holdNextRead()`.
    public var isHoldingARead: Bool { lock.withLock { heldRead != nil } }

    public init() {}

    // MARK: - Programming the fake

    /// Make reads for `key`'s account return `value`.
    public func setValue<Value: Codable & Sendable>(_ value: Value, for key: KeychainKey<Value>) throws {
        let data = try JSONEncoder().encode(value)
        lock.withLock { behaviors[key.account] = .value(data) }
    }

    /// Make reads for `account` return nil (confirmed-absent).
    public func setAbsent(account: String) {
        lock.withLock { behaviors[account] = .absent }
    }

    /// Make reads for `account` throw `error` (a read FAULT, not a confirmed nil).
    public func setReadError(account: String, error: Error) {
        lock.withLock { behaviors[account] = .error(error) }
    }

    /// Parks the next read of `account` until `releaseHeldRead()`, a Keychain slow to unlock. The
    /// read answers what was stored when it was asked.
    public func holdNextRead(account: String) {
        lock.withLock { heldAccount = account }
    }

    public func releaseHeldRead() {
        let held = lock.withLock {
            defer { heldRead = nil }
            return heldRead
        }
        held?.resume()
    }

    /// Make deletes for `account` throw `error`, leaving the item in place.
    public func setDeleteError(account: String, error: Error) {
        lock.withLock { deleteErrors[account] = error }
    }

    /// Make every store throw `error`, saving nothing, as a locked device does; nil saves again.
    public func setStoreError(_ error: Error?) {
        lock.withLock { storeError = error }
    }

    // MARK: - KeychainStoring

    public func store<Value: Codable & Sendable>(_ value: Value, for key: KeychainKey<Value>) async throws {
        let data = try JSONEncoder().encode(value)
        let refusal: Error? = lock.withLock {
            _storeCalls.append(key.account)
            if let storeError { return storeError }
            behaviors[key.account] = .value(data)
            return nil
        }
        if let refusal { throw refusal }
    }

    public func read<Value: Codable & Sendable>(_ key: KeychainKey<Value>) async throws -> Value? {
        let (behavior, parks) = lock.withLock {
            _readCalls.append(key.account)
            defer { if heldAccount == key.account { heldAccount = nil } }
            return (behaviors[key.account], heldAccount == key.account)
        }
        if parks {
            await withCheckedContinuation { continuation in lock.withLock { heldRead = continuation } }
        }
        switch behavior {
        case .value(let data):
            return try JSONDecoder().decode(Value.self, from: data)
        case .absent:
            return nil
        case .error(let error):
            throw error
        case nil:
            // Unconfigured account behaves like the real Keychain's
            // errSecItemNotFound: a confirmed-absent nil.
            return nil
        }
    }

    public func delete<Value: Codable & Sendable>(_ key: KeychainKey<Value>) async throws {
        let refusal: Error? = lock.withLock {
            _deleteCalls.append(key.account)
            guard let error = deleteErrors[key.account] else {
                behaviors.removeValue(forKey: key.account)
                return nil
            }
            return error
        }
        if let refusal { throw refusal }
    }
}
