import SwiftUI

/// What the settings pages draw themselves. The rows are the system list's.
enum SettingsMetrics {
    /// A page's picture. Beside a tvOS settings list it is the size the system's Settings app draws
    /// the picture in its left half.
    static var lockupTile: CGFloat {
        #if os(tvOS)
        320
        #else
        64
        #endif
    }
}
