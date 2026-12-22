import SwiftUI
import ParallaxFeatures
import ParallaxJellyfin

/// One signed-out Jellyfin server row, with its sign-in-again / remove prompt.
///
/// Shared by Settings and the logged-out Connect screen, because a server can lose its session in
/// both places: revoked at runtime while you're browsing (`ServerStore.invalidateSession`), or
/// unreadable at launch (lost Keychain slot). If it was your ONLY source you're routed to Connect
/// and never see Settings at all — so without this on both surfaces the row you kept would be
/// invisible exactly when it's most needed, and the way back would be retyping the address.
///
/// Deliberately passive: a row that sits in a list, with the prompt appearing only on tap. Nothing
/// auto-presents and nothing is modal until you ask — a dead token is a thing to fix when you feel
/// like it, not an interruption, and any other servers keep working meanwhile.
///
/// A single ROW rather than the whole `ForEach`, so it stays one declared subview per server:
/// `SettingsGroup` interleaves its hairlines via `Group(subviews:)`, which flattens `ForEach` but
/// treats a custom view as one opaque leaf — a wrapper here would collapse every signed-out server
/// into a single undivided block.
struct SignedOutServerButton: View {
    let server: SignedOutServerRow
    let onSignIn: (SignedOutServerRow) -> Void
    let onRemove: (ServerID) -> Void

    /// Per-row, so the row owns its own presentation instead of the parent tracking which row is
    /// prompting and every row comparing ids against it.
    @State private var isPrompting = false

    var body: some View {
        Button { isPrompting = true } label: {
            SettingsRowLabel(
                image: "JellyfinGlyph",
                iconSize: IconSize.server,
                title: server.title,
                subtitle: SettingsRowLabel.serverSubtitle(full: server.subtitle, short: server.shortSubtitle)
            )
        }
        .tvListRowButton()
        .accessibilityHint("Sign in again or remove this server")
        // Attached per-row (not on the list) so iPad's popover rendering anchors to the tapped row.
        .confirmationDialog(
            server.promptTitle,
            isPresented: $isPrompting,
            titleVisibility: .visible
        ) {
            Button("Sign In Again") { onSignIn(server) }
            Button("Remove Server", role: .destructive) { onRemove(server.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(server.promptMessage)
        }
    }
}
