import Foundation

/// The app's bundle identity, read once from Info.plist — the single source for version strings.
/// Read into `AppEnvironment.live()`, which hands it to the Jellyfin client identity and About's Version row.
enum AppInfo {
    /// Marketing version, e.g. "1.0".
    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    /// Build number, e.g. "142".
    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }
}
