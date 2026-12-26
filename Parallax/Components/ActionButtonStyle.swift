import SwiftUI

extension PrimitiveButtonStyle where Self == ProminentActionStyle {
    /// The one action a screen is asking for. An action among other content takes the system's `.glass`.
    static var prominentAction: ProminentActionStyle { ProminentActionStyle() }
}

/// The system's prominent button: flat and tinted on iPhone and iPad, gray while disabled. It draws
/// its label white, and the app's tint is white in dark mode, so the label's color is set here.
/// Apple TV has no tint and inverts the label itself.
struct ProminentActionStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        Button(configuration).buttonStyle(.glassProminent)
        #else
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.foregroundStyle(isEnabled ? Color.buttonLabel : Color.tertiaryLabel)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        #endif
    }
}

#if DEBUG
#Preview("Action buttons", arguments: [ColorScheme.dark, .light]) { scheme in
    VStack(spacing: Space.s22) {
        ForEach([true, false], id: \.self) { enabled in
            HStack(spacing: Space.s16) {
                Button("Connect") {}.buttonStyle(.prominentAction)
                Button("Try Again", systemImage: "arrow.clockwise") {}.buttonStyle(.prominentAction)
                Button("Not Now") {}.buttonStyle(.glass)
            }
            .disabled(!enabled)
        }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .screenFloor()
    #if !os(tvOS)
    .tint(Color.label)
    #endif
    .preferredColorScheme(scheme)
}
#endif
