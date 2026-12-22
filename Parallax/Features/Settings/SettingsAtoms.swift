import SwiftUI

/// The leading selection circle on a library/folder picker row (handoff `.selc`). An empty ring,
/// or a filled disc and check once the path becomes a library. Filled with `Color.buttonFill` so it
/// reads as the same ink/white "selected" token the primary button uses.
struct SelectionCircle: View {
    let isOn: Bool

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(isOn ? Color.clear : Color.tertiaryLabel, lineWidth: SettingsMetrics.selectionCircleStroke)
            Circle()
                .fill(isOn ? Color.buttonFill : Color.clear)
            if isOn {
                Image(systemName: "checkmark")
                    .font(.selectionCheck)
                    .foregroundStyle(Color.buttonLabel)
            }
        }
        .frame(width: SettingsMetrics.selectionCircle, height: SettingsMetrics.selectionCircle)
        .animation(.pressDim, value: isOn)
        .accessibilityHidden(true)
    }
}

/// A status pill — the server-detail "Connected" LED chip and the tvOS header version pill (handoff
/// `.statuspill` / `.tv-idhead .pill`). A leading dot-LED or SF Symbol, then a label, on a soft `fill`
/// capsule.
struct StatusPill: View {
    enum Lead: Equatable {
        /// A coloured status LED (e.g. `Color.ok` for Connected).
        case led(Color)
        /// A small SF Symbol (e.g. `info.circle` for the version pill).
        case symbol(String)
    }

    let lead: Lead
    let text: String

    var body: some View {
        HStack(spacing: Space.s8) {
            switch lead {
            case .led(let color):
                Circle()
                    .fill(color)
                    .frame(width: IconSize.led, height: IconSize.led)
            case .symbol(let name):
                Image(systemName: name)
                    .font(.rowSubtitle)
                    .foregroundStyle(Color.secondaryLabel)
            }
            Text(text)
                .font(.statusPill)
                .foregroundStyle(Color.secondaryLabel)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .capsuleLabel()
        .accessibilityElement(children: .combine)
    }
}

/// One status chip's data, for an identity hero's pill row.
struct StatusPillData: Identifiable {
    let lead: StatusPill.Lead
    let text: String
    var id: String { text }
}

/// The centered identity header atop a server-detail screen (handoff `.dhead` / `.tv-idhead`): the
/// source glyph, its name, a meta line, and a row of status chips. iOS draws a bare glyph; tvOS sets it
/// in a filled surface tile. The status `pills` — connection state + version (Jellyfin) or account (SMB)
/// — render the SAME on every platform: separate chips, not a single combined pill.
struct ServerIdentityHero: View {
    var systemImage: String? = nil
    /// A template image asset for the glyph, used in place of an SF Symbol when set (tinted like the
    /// symbol — a monochrome template, e.g. `JellyfinGlyph`). Rendered via `TemplateGlyph`, which sizes
    /// it slightly larger than a symbol so the light mark reads the same size as a wide SF Symbol.
    var image: String? = nil
    let name: String
    let meta: String
    /// Header status chips — the connection LED plus the version (Jellyfin) or account (SMB) badge.
    /// Separate pills, identical on iOS / iPadOS / tvOS (handoff `.tv-idhead .pills`).
    var pills: [StatusPillData] = []

    var body: some View {
        VStack(spacing: heroSpacing) {
            #if os(tvOS)
            IconTile(systemImage: systemImage, image: image)
            #else
            if let image {
                TemplateGlyph(name: image, size: IconSize.lockup)
                    .foregroundStyle(Color.label)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.leadingSymbol(IconSize.lockup))
                    .foregroundStyle(Color.label)
            }
            #endif
            VStack(spacing: Space.s3) {
                Text(name)
                    .font(.lockupTitle)
                    .foregroundStyle(Color.label)
                    .lineLimit(1)
                Text(meta)
                    .font(.lockupSubtitle)
                    .foregroundStyle(Color.secondaryLabel)
                    .lineLimit(1)
            }
            HStack(spacing: Space.s12) {
                // Keyed by position, not StatusPillData.id (== text): two pills with the same text
                // (e.g. an SMB account that happens to read "Connected") would collide and drop a chip.
                ForEach(Array(pills.enumerated()), id: \.offset) { _, pill in
                    StatusPill(lead: pill.lead, text: pill.text)
                }
            }
            .padding(.top, Space.s3)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, Space.s8)
    }

    private var heroSpacing: CGFloat {
        #if os(tvOS)
        Space.s30
        #else
        Space.s8
        #endif
    }
}

/// The centered intro lockup for a task screen (handoff `.intro` / `.formhead`): the app icon (or a
/// glyph) over a title and a one-line explainer. Used by the Add-Server "choose type" step and the
/// sign-in forms' headers.
struct FormIntroHeader: View {
    var glyph: BrandTile.Glyph = .brandIcon
    let title: String
    var subtitle: String? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        #if os(tvOS)
        VStack(spacing: Space.s30) {
            BrandTile(glyph: glyph, colorScheme: colorScheme)
                .equatable()
            VStack(spacing: Space.s8) {
                Text(title)
                    .font(.lockupTitle)
                if let subtitle {
                    Text(subtitle)
                        .font(.lockupSubtitle)
                        .foregroundStyle(Color.secondaryLabel)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: AppLayout.settingsContentWidth)
                }
            }
        }
        .frame(maxWidth: .infinity)
        #else
        VStack(spacing: Space.s16) {
            BrandTile(glyph: glyph, colorScheme: colorScheme)
                .equatable()
            VStack(spacing: Space.s3) {
                Text(title)
                    .font(.pageTitle)
                    .foregroundStyle(Color.label)
                if let subtitle {
                    Text(subtitle)
                        .font(.authSubtitle)
                        .foregroundStyle(Color.secondaryLabel)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .frame(maxWidth: .infinity)
        #endif
    }
}

/// An inline load-failure card: a centered message over a glass Retry button. Shared by the Visible
/// Libraries picker and the SMB folder picker so their identical error states can't drift apart.
struct SettingsRetryError<Focus: Hashable>: View {
    let message: String
    /// tvOS focus handle for the Retry button: the screen's focus state, and the value that means
    /// Retry. A failure that lands ASYNCHRONOUSLY replaces whatever row held focus while the load
    /// ran, so the owning screen needs a way to pull focus onto Retry instead of leaving it stranded
    /// on an unrelated row. Only screens with that shape pass it; the rest leave it nil and the focus
    /// engine's own placement stands.
    let retryFocus: (binding: FocusState<Focus?>.Binding, value: Focus)?
    let onRetry: () -> Void

    init(
        message: String,
        retryFocus: (binding: FocusState<Focus?>.Binding, value: Focus)?,
        onRetry: @escaping () -> Void
    ) {
        self.message = message
        self.retryFocus = retryFocus
        self.onRetry = onRetry
    }

    var body: some View {
        VStack(spacing: Space.s12) {
            Text(message)
                .font(.formStatus)
                .foregroundStyle(Color.secondaryLabel)
                .multilineTextAlignment(.center)
            Button("Retry", action: onRetry)
                .buttonStyle(.glass)
                .tvFocused(retryFocus)
        }
        .frame(maxWidth: .infinity)
        .padding(Space.s30)
    }
}

extension SettingsRetryError where Focus == Never {
    init(message: String, onRetry: @escaping () -> Void) {
        self.init(message: message, retryFocus: nil, onRetry: onRetry)
    }
}

#if DEBUG
/// The Jellyfin sign-in header glyph: the `JellyfinGlyph` template mark on the inverted brand tile
/// (`BrandTile.Glyph.templateImage`), sized to match an SF Symbol on the same tile. Confirms the mark
/// reads balanced on the tile (not lost) after the asset's optical padding.
#Preview("Form intro · Jellyfin tile", traits: .sizeThatFitsLayout) {
    FormIntroHeader(
        glyph: .templateImage("JellyfinGlyph"),
        title: "Sign In to Jellyfin",
        subtitle: "Enter your server address and account."
    )
    .padding(40)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .screenFloor()
    .preferredColorScheme(.dark)
}
#endif
