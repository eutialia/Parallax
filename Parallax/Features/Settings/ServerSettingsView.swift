import SwiftUI
import ParallaxCore
import ParallaxJellyfin
import ParallaxFeatures

/// Per-Jellyfin-server settings detail (handoff 3h) — pushed from a server row in `SettingsView`. The
/// VM-wiring shell: it maps the `Session` + `SettingsViewModel` into plain values + callbacks for
/// `ServerSettingsContentView`, and fetches the server version + reachability from the PUBLIC
/// `/System/Info/Public` endpoint (one call yields both: a successful fetch IS the "Connected" proof —
/// there's no live status stream, so this is a point-in-time check on appear). "Remove Server" is the
/// destructive sign-out (drops the session + token); the visible-libraries picker is wired in a later step.
struct ServerSettingsView: View {
    let session: Session
    let vm: SettingsViewModel
    let app: AppModel
    /// Pops this page. Not `\.dismiss`: a view that reads it and owns a `navigationDestination`
    /// re-renders on every change to it, and the pushed page's `tvHidesTabSidebar` changes it on
    /// every pass, so the push loops the render graph forever on tvOS.
    let onRemoved: () -> Void

    @State private var isConfirmingRemove = false
    @State private var showingVisibleLibraries = false
    @State private var model: ServerSettingsModel

    init(session: Session, vm: SettingsViewModel, app: AppModel, onRemoved: @escaping () -> Void) {
        self.session = session
        self.vm = vm
        self.app = app
        self.onRemoved = onRemoved
        _model = State(initialValue: ServerSettingsModel(session: session, app: app))
    }

    /// Green LED only when reachable; a muted tertiary dot while checking or offline.
    private var statusLed: Color {
        model.status == .connected ? Color.ok : Color.tertiaryLabel
    }

    var body: some View {
        ServerSettingsContentView(
            title: model.title,
            meta: model.heroMeta,
            host: model.host,
            versionText: model.versionText,
            statusText: model.statusText,
            statusLed: statusLed,
            visibleLibrariesLabel: model.visibleSummary,
            removeError: model.removeError,
            onVisibleLibraries: { showingVisibleLibraries = true },
            onRemove: { isConfirmingRemove = true }
        )
        .navigationDestination(isPresented: $showingVisibleLibraries) {
            VisibleLibrariesView(session: session, app: app)
                .tvHidesTabSidebar()
        }
        .task {
            await model.probeServer()
        }
        .task {
            await model.run()
        }
        .confirmationDialog("Remove this server?", isPresented: $isConfirmingRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                Task {
                    // Gone: pop, or the user is stranded on a page for a server that no longer
                    // exists (a no-op when it was the last source and login replaced the panel).
                    // Not gone: stay, so the page says why.
                    if await model.remove(from: vm) { onRemoved() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.removeMessage)
        }
    }
}

/// Pure, previewable presentation of the Jellyfin server detail: identity hero + Connection / Libraries
/// sections + the destructive Remove. Holds no view model — the parent maps VM state into plain values +
/// callbacks, so this renders in a `#Preview` with mock data.
struct ServerSettingsContentView: View {
    let title: String
    let meta: String
    let host: String
    let versionText: String
    let statusText: String
    var statusLed: Color = Color.ok
    let visibleLibrariesLabel: String
    var removeError: String? = nil
    let onVisibleLibraries: () -> Void
    let onRemove: () -> Void

    var body: some View {
        SettingsScaffold(showsBrand: false) {
            ServerIdentityHero(
                image: "JellyfinGlyph",
                name: title,
                meta: meta,
                pills: [
                    StatusPillData(lead: .led(statusLed), text: statusText),
                    StatusPillData(lead: .symbol("info.circle"), text: versionText),
                ]
            )

            SettingsGroup(title: "Connection") {
                SettingsRowLabel(systemImage: "globe", title: "Address", value: host)
            }

            SettingsGroup(
                title: "Libraries",
                footer: "Choose which of this server’s libraries appear in Parallax."
            ) {
                SettingsListRow(
                    systemImage: "books.vertical",
                    title: "Visible Libraries",
                    value: visibleLibrariesLabel,
                    accessory: .chevron,
                    action: onVisibleLibraries
                )
            }

            SettingsGroup {
                SettingsListRow(systemImage: "trash", title: "Remove Server", role: .destructive, action: onRemove)
            }

            if let removeError {
                Text(removeError)
                    .font(.footnote)
                    .foregroundStyle(Color.destructive)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SettingsMetrics.headerInset)
            }
        }
        .navigationTitle(title)
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

#if DEBUG
private struct JellyfinServerDetailPreview: View {
    var body: some View {
        NavigationStack {
            ServerSettingsContentView(
                title: "home-jellyfin",
                meta: "Jellyfin · admin",
                host: "jellyfin.example.lan",
                versionText: "Jellyfin 12.2.0",
                statusText: "Connected",
                visibleLibrariesLabel: "4 of 6",
                onVisibleLibraries: {},
                onRemove: {}
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenFloor()
    }
}

#if os(tvOS)
#Preview("Jellyfin server detail (tvOS)", traits: .fixedLayout(width: 1920, height: 1080)) { JellyfinServerDetailPreview() }
#else
#Preview("Jellyfin server detail (iOS)", traits: .fixedLayout(width: 540, height: 800)) { JellyfinServerDetailPreview() }
#endif
#endif
