import Foundation
import os

/// User defaults that live and die with the instance, for a test that needs the app's preferences
/// edge. Every typed getter and setter routes through these three overrides, so nothing reaches
/// `cfprefsd`.
///
/// Never stand in a `UserDefaults(suiteName:)` for this: `cfprefsd` keeps every suite's plist in
/// `~/Library/Preferences` after `removePersistentDomain`, and holds a descriptor open per emptied
/// suite until an idle sweep, so a fast suite exhausts its descriptors and starves every process
/// on the Mac that reads preferences.
public final class InMemoryDefaults: UserDefaults, @unchecked Sendable {
    private let values: OSAllocatedUnfairLock<[String: Any]>

    public init(_ values: [String: Any] = [:]) {
        self.values = OSAllocatedUnfairLock(uncheckedState: values)
        super.init(suiteName: nil)!
    }

    override public func object(forKey defaultName: String) -> Any? {
        values.withLockUnchecked { $0[defaultName] }
    }

    override public func set(_ value: Any?, forKey defaultName: String) {
        values.withLockUnchecked { $0[defaultName] = value }
    }

    override public func removeObject(forKey defaultName: String) {
        values.withLockUnchecked { $0[defaultName] = nil }
    }
}
