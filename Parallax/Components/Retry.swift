import SwiftUI
import ParallaxFeatures

/// The button that runs a failed load again, everywhere but the player, whose buttons are the HUD's.
struct RetryButton: View {
    enum Place {
        /// Nothing else on the screen can be used until this works.
        case onlyWayForward
        /// The failure is one part of a screen that otherwise works.
        case amongContent
    }

    let place: Place
    let action: () -> Void

    var body: some View {
        switch place {
        case .onlyWayForward:
            button.buttonStyle(.prominentAction)
        case .amongContent:
            button.buttonStyle(.glass).controlSize(.besideText)
        }
    }

    private var button: some View {
        Button(RetryWords.title, systemImage: "arrow.clockwise") { action() }
    }
}

/// One line saying what didn't load, with its retry: a section of Favorites, a refresh of a library,
/// a server's shares.
struct RetryNotice<Focus: Hashable>: View {
    let message: String
    /// For a screen that moves tvOS focus onto the button when the failure replaces the row that
    /// had it.
    var focus: (binding: FocusState<Focus?>.Binding, value: Focus)?
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: Space.s8) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.notice)
                .foregroundStyle(Color.secondaryLabel)
            Spacer(minLength: Space.s8)
            RetryButton(place: .amongContent, action: onRetry)
                .tvFocused(focus)
        }
        .accessibilityElement(children: .combine)
        // The button is at the far end of the line, out of reach of a poster below its start.
        .tvFocusSection()
    }
}

extension RetryNotice where Focus == Never {
    init(message: String, onRetry: @escaping () -> Void) {
        self.init(message: message, focus: nil, onRetry: onRetry)
    }
}

#if DEBUG
#Preview("Retry", arguments: [ColorScheme.dark, .light]) { scheme in
    VStack(spacing: Space.s30) {
        RetryButton(place: .onlyWayForward) {}
        RetryNotice(message: "Couldn’t reach Living Room.") {}
        RetryNotice(message: "The media share isn’t available on this server. It may be offline, renamed, or no longer shared.") {}
    }
    .padding(Space.s22)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .screenFloor()
    #if !os(tvOS)
    .tint(Color.label)
    #endif
    .preferredColorScheme(scheme)
}
#endif
