import SwiftUI

/// Shared vocabulary for the player's transient overlay scrims (loading, seek,
/// error): the near-black dim wash they sit on. The scrims are deliberately monochrome
/// white-on-dark — no brand accent — matching the redesigned player chrome.
///
/// App target only: pure SwiftUI, no platform conditionals.
enum PlayerScrimStyle {
    #if DEBUG
    /// Stand-in "paused video frame" behind scrim previews. Previews only —
    /// shipped scrims always sit over real player output.
    static let previewBackdrop = Color(red: 0.05, green: 0.05, blue: 0.06)

    /// The full-bleed preview stand-in as a view — the gradient wash every scrim
    /// preview beds on. One home so the treatment can't drift per preview.
    static var previewBed: some View {
        LinearGradient(colors: [previewBackdrop, .black],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
    }
    #endif

    /// Full-bleed dim layer. Never intercepts touches — the chrome underneath (scrubber,
    /// track menus) stays live while a scrim shows.
    static func dim(_ wash: Color) -> some View {
        wash
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}
