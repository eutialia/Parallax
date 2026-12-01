import SwiftUI
import ParallaxFeatures

/// Heart control over hero/detail backdrops — wraps `CircleGlassButton` so every screen
/// shares the same iconography and accessibility label.
struct FavoriteActionButton: View {
    let toggle: FavoriteToggle
    let action: () -> Void

    var body: some View {
        CircleGlassButton(
            systemImage: toggle.systemImage,
            accessibilityLabel: toggle.accessibilityLabel,
            action: action
        )
        .accessibilityAddTraits(toggle.isSelected ? .isSelected : [])
    }
}
