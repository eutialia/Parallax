import SwiftUI

/// A form's action, as wide as the form. iPhone and iPad draw a flat button in a row of its
/// own: glass grows under a finger, and the row cuts off its ends. On Apple TV the row is the button.
struct FormButton: View {
    enum Strength {
        /// What the form is for.
        case prominent
        /// Another way to go.
        case quiet
    }

    let title: String
    var systemImage: String? = nil
    var strength = Strength.prominent
    /// Puts a spinner beside the title, which stays: on the connect forms it becomes Cancel, the
    /// only way out of an attempt in flight.
    var isWorking: Bool = false
    let action: () -> Void

    var body: some View {
        #if os(tvOS)
        button
        #else
        Group {
            switch strength {
            case .prominent: button.buttonStyle(.prominentAction)
            case .quiet: button.buttonStyle(.bordered)
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.formButton)
        .buttonSizing(.flexible)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: Space.s3, leading: 0, bottom: Space.s3, trailing: 0))
        .listRowSeparator(.hidden)
        #endif
    }

    private var button: some View {
        Button { action() } label: {
            HStack(spacing: Space.s12) {
                if isWorking {
                    ProgressView()
                        #if !os(tvOS)
                        .controlSize(.besideText)
                        .tint(strength == .prominent ? Color.buttonLabel : Color.label)
                        #endif
                }
                if let systemImage { Image(systemName: systemImage) }
                Text(title).tvRowTitle()
            }
            #if os(tvOS)
            .frame(maxWidth: .infinity)
            #endif
        }
    }
}
