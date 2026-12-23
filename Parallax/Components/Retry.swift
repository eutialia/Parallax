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

/// One line saying what didn't load, with its retry: a section of Favorites, a refresh of a library.
/// A settings list says it in rows instead.
struct RetryNotice: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: Space.s8) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.notice)
                .foregroundStyle(Color.secondaryLabel)
            Spacer(minLength: Space.s8)
            RetryButton(place: .amongContent, action: onRetry)
        }
        .accessibilityElement(children: .combine)
        // The button is at the far end of the line, out of reach of a poster below its start.
        .tvFocusSection()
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
