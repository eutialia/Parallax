import Foundation
import ParallaxFeatures

extension LicenseDoc {
    /// The bundled license text, loaded once per document (SwiftUI can re-evaluate a body often,
    /// and GPLv3 is 35 KB). Missing resource = packaging bug; surfaced as visible text rather
    /// than a crash so a broken build still renders the screen.
    @MainActor var text: String {
        if let cached = Self.textCache[self] { return cached }
        let loaded: String
        if let url = Bundle.main.url(forResource: rawValue, withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            loaded = text
        } else {
            loaded = "License text \(rawValue).txt is missing from this build."
        }
        Self.textCache[self] = loaded
        return loaded
    }

    @MainActor private static var textCache: [LicenseDoc: String] = [:]
}
