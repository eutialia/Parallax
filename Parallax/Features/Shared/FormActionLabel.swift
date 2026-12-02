import SwiftUI

/// Visual treatment for a full-width form CTA (auth + settings). FLAT — Liquid Glass is reserved
/// for the player + system bars.
enum FormActionStyle {
    /// Bright `buttonFill` pill — the screen's #1 action (Connect). Deep ink by day, white by night.
    case solid
    /// Secondary flat pill — `fill` + hairline (Quick Connect, Add Server, …).
    case glass
}

extension View {
    /// Lays a label out as a full-width form action, led by a spinner while working. The title
    /// stays visible then: on the connect flows it becomes "Cancel", the only way out of an
    /// attempt in flight.
    func formActionLabel(isWorking: Bool = false) -> some View {
        modifier(FormActionLabelModifier(isWorking: isWorking))
    }

    /// Apply to the Button wrapping a `formActionLabel`. iOS and iPadOS draw the flat pill. On
    /// tvOS the button is a row of the settings list and the system draws it.
    @ViewBuilder
    func formActionButton(_ style: FormActionStyle) -> some View {
        #if os(tvOS)
        self
        #else
        buttonStyle(FlatFormButtonStyle(role: style))
        #endif
    }
}

private struct FormActionLabelModifier: ViewModifier {
    var isWorking = false
    #if !os(tvOS)
    /// Matches the iOS text fields' `baseControlHeight` so the CTA reads as the same height; scales
    /// with Dynamic Type so the label never clips.
    @ScaledMetric(relativeTo: .headline) private var height: CGFloat = 50
    #endif

    func body(content: Content) -> some View {
        HStack(spacing: Space.s12) {
            if isWorking { ProgressView() }
            content
        }
        .frame(maxWidth: .infinity)
        #if !os(tvOS)
        .font(.rowTitle)
        .frame(height: height)
        #endif
    }
}

#if !os(tvOS)
/// Flat form CTA: solid `buttonFill` (primary) or `fill` + hairline (secondary). Dims on press,
/// reads as unavailable when disabled.
private struct FlatFormButtonStyle: ButtonStyle {
    let role: FormActionStyle
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(labelColor)
            // The working spinner reads the tint, not the foreground: keep both on one color or
            // the spinner vanishes on the white fill in dark mode.
            .tint(labelColor)
            .flatControlFill(focused: false, rest: restFill, hairline: hairline, in: Capsule())
            .opacity(opacity(pressed: configuration.isPressed))
            .animation(.pressDim, value: configuration.isPressed)
    }

    private var restFill: Color { role == .solid ? Color.buttonFill : Color.fill }
    private var hairline: Color? { role == .solid ? nil : Color.separator }

    private var labelColor: Color {
        // Disabled: re-resolve the label against the pill's OWN fill, not the page ink (page ink over
        // `buttonFill` lands ~1.1:1). The solid pill keeps off-white `buttonLabel` dimmed to 72% (legible
        // on the ink/white fill); the glass pill's ground is the page-tinted `fill`, where
        // `secondaryLabel` stays legible.
        if !isEnabled { return role == .solid ? Color.buttonLabel.opacity(0.72) : Color.secondaryLabel }
        return role == .solid ? Color.buttonLabel : Color.label
    }

    private func opacity(pressed: Bool) -> Double {
        if !isEnabled { return role == .solid ? 0.5 : 0.55 }
        return pressed ? 0.9 : 1
    }
}

#Preview("Form CTA parity") {
    VStack(spacing: Space.s22) {
        // Text-field stand-in at the shared form-control height — the CTAs below should read as the
        // same height (LoginView stacks them in one column).
        RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
            .fill(Color.fill)
            .frame(height: 50)
            .overlay(
                Text("field · height 50")
                    .font(.footnote)
                    .foregroundStyle(Color.secondaryLabel)
            )
        Button {} label: {
            Text("Connect").formActionLabel()
        }
        .formActionButton(.solid)
        Button {} label: {
            Label("Use Quick Connect", systemImage: "bolt.fill").formActionLabel()
        }
        .formActionButton(.glass)
    }
    .padding(Space.s22)
    .background(Color.background)
}

#Preview("Form CTA parity · dark") {
    VStack(spacing: Space.s22) {
        RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
            .fill(Color.fill)
            .frame(height: 50)
            .overlay(
                Text("field · height 50")
                    .font(.footnote)
                    .foregroundStyle(Color.secondaryLabel)
            )
        Button {} label: {
            Text("Connect").formActionLabel()
        }
        .formActionButton(.solid)
        Button {} label: {
            Label("Use Quick Connect", systemImage: "bolt.fill").formActionLabel()
        }
        .formActionButton(.glass)
    }
    .padding(Space.s22)
    .background(Color.background)
    .preferredColorScheme(.dark)
}

/// Disabled-state proof: the CTAs must read as DISABLED (dimmed but legible label), never a blank
/// pill. Left column enabled, right disabled.
private struct DisabledCTAProof: View {
    var body: some View {
        Grid(horizontalSpacing: Space.s18, verticalSpacing: Space.s22) {
            GridRow {
                cta(.solid, disabled: false)
                cta(.solid, disabled: true)
            }
            GridRow {
                cta(.glass, disabled: false)
                cta(.glass, disabled: true)
            }
        }
        .padding(Space.s22)
        .background(Color.background)
    }

    @ViewBuilder
    private func cta(_ style: FormActionStyle, disabled: Bool) -> some View {
        Button {} label: {
            Text(disabled ? "Disabled" : "Enabled").formActionLabel()
        }
        .formActionButton(style)
        .disabled(disabled)
    }
}

#Preview("CTA disabled state · light") {
    DisabledCTAProof().preferredColorScheme(.light)
}

#Preview("CTA disabled state · dark") {
    DisabledCTAProof().preferredColorScheme(.dark)
}
#endif
