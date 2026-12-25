import SwiftUI
import ParallaxCore
import ParallaxJellyfin
import ParallaxFeatures

/// The app's settings surface — the server list plus the add-server → sign-in flow, so server
/// management lives in one place. Shown two ways: a centered form sheet on iPad (from the sidebar
/// footer; `isModal` adds a Done button), and an inline tab on iPhone and tvOS (the tab bar is the exit).
///
/// The view itself is the VM-wiring shell; `SettingsContentView` is the pure, previewable presentation.
///
/// The iPad sheet is presented from the stable `RootView`, above `RootTabView`'s `.id(activeServerID)`
/// remount, so switching or adding a server (which re-points the router) doesn't tear the panel down.
struct SettingsView: View {
    /// Presented modally as a sheet (iPad) vs. embedded as a tab (iPhone / tvOS). Modal gets a Done
    /// button to dismiss; the tab relies on the tab bar as its exit.
    let isModal: Bool

    let app: AppModel
    @State private var viewModel: SettingsViewModel
    /// Holds `Route` and `AddServerRoute` values.
    @State private var path = NavigationPath()
    /// iPhone only: the Add-Server task presents as its OWN page sheet (option #1 / Modality HIG —
    /// Settings is a tab there, not a sheet, so a fresh sheet with a Cancel is correct). iPad pushes the
    /// task within the existing form sheet (no stacked sheets); tvOS pushes full-screen.
    @State private var presentingAddServer = false

    /// Pushed leaves of the settings stack. A server row drills into its detail; `Add Server` opens the
    /// choose-type step, which pushes the matching sign-in form — all inside this stack, so the whole
    /// add task is literally part of Settings.
    enum Route: Hashable {
        case server(Session)
        case visibleLibraries(Session)
        case fileServer(FileServerRef)
        case addServerChoose
        case playback
        case trackLanguage(TrackLanguageSetting)
        case subtitles
        case about
        case license(Acknowledgement)
        case diagnostics
        /// One saved run's log. Carries the whole session value rather than an id — it is `Hashable`
        /// and `Sendable` already, and re-deriving it from a file name in the destination would race
        /// the pruning that happens at every launch.
        case diagnosticsSession(DiagnosticsSession)
        /// tvOS only: serve the logs over the LAN, since tvOS has no share sheet.
        case diagnosticsHandoff
    }

    init(app: AppModel, isModal: Bool = false) {
        self.app = app
        self.isModal = isModal
        _viewModel = State(initialValue: SettingsViewModel(app: app))
    }

    var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationTitle("Settings")
                #if !os(tvOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    if isModal {
                        ToolbarItem(placement: .confirmationAction) {
                            // A LEAF view owns the `\.dismiss` read. Reading it HERE (in the view
                            // that also owns the NavigationStack) created an infinite render loop:
                            // `DismissAction`'s identity tracks the navigation state, so any push
                            // inside the stack re-rendered SettingsView, which rebuilt the stack,
                            // which changed dismiss again — the tvOS add-SMB "freeze" (27k
                            // `_dismiss changed` re-renders/45s, found via `Self._printChanges()`).
                            SettingsDoneButton()
                        }
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    destination(for: route)
                        .tvHidesTabSidebar()
                }
                .addServerDestinations(app: app, onSignedIn: handleAddedServer, onAdded: handleAddedFileServer)
                #if !os(tvOS)
                .sheet(isPresented: $presentingAddServer) {
                    AddServerFlow(
                        app: app,
                        onSignedIn: handleAddedServer,
                        onAdded: handleAddedFileServer,
                        onClose: { presentingAddServer = false }
                    )
                }
                #endif
        }
        // No floor here: signed-in tvOS rides the single screen floor `RootView` paints behind the
        // whole tab host, and on iOS the scaffold paints per page. Only the logged-out Connect
        // stack, mounted outside the tab host, carries `tvSettingsFloor()`.
        // Presentation modifiers only take effect when Settings is shown as a SHEET (iPad). On
        // iPhone/tvOS it's an embedded tab with no presentation to size or back, so both are inert there.
        #if !os(tvOS)
        .presentationSizing(.form)
        #endif
        .presentationBackground(BackgroundField.style)
        .task { await viewModel.refresh() }
    }

    @ViewBuilder
    private func destination(for route: Route) -> some View {
        switch route {
        case .server(let session):
            ServerSettingsView(session: session, vm: viewModel, app: app, onRemoved: popToRoot)
        case .visibleLibraries(let session):
            VisibleLibrariesView(session: session, app: app)
        case .fileServer(let ref):
            FileServerSettingsView(ref: ref, vm: viewModel, app: app, onRemoved: popToRoot)
        case .addServerChoose:
            AddServerChooseView()
        case .playback:
            PlaybackSettingsView(preferences: app.trackPreferences, offersJellyfinSave: viewModel.offersJellyfinSave)
        case .trackLanguage(let setting):
            TrackLanguageView(setting: setting, preferences: app.trackPreferences)
        case .subtitles:
            SubtitleSettingsView()
        case .about:
            AboutView(versionText: app.versionText)
        case .license(let entry):
            LicenseTextView(entry: entry)
        case .diagnostics:
            DiagnosticsView(app: app)
        case .diagnosticsSession(let session):
            DiagnosticsSessionView(app: app, session: session)
        case .diagnosticsHandoff:
            #if os(tvOS)
            DiagnosticsHandoffView(app: app)
            #else
            EmptyView()
            #endif
        }
    }

    private var root: some View {
        SettingsContentView(
            jellyfinServers: viewModel.jellyfinRows,
            fileServers: viewModel.fileServerRows,
            signedOutJellyfinServers: viewModel.signedOutRows,
            onSignInSignedOut: { path.append(AddServerRoute.signInAgain($0.signInAddress)) },
            onRemoveSignedOut: { id in Task { await viewModel.removeSignedOutServer(id) } },
            onAddServer: {
                // iPad (Settings IS a form sheet) and tvOS push the task in place; iPhone presents it
                // as its own page sheet so Cancel aborts the whole flow in one tap (option #1).
                #if os(tvOS)
                path.append(Route.addServerChoose)
                #else
                if isModal { path.append(Route.addServerChoose) } else { presentingAddServer = true }
                #endif
            },
            storage: { ThumbnailCacheCard(app: app) }
        )
    }

    private func popToRoot() { path = NavigationPath() }

    /// After a Jellyfin sign-in: re-point the router at the now-active server, then pop back to the
    /// list so the new server is visible.
    private func handleAddedServer() {
        Task {
            await viewModel.didAddServer()
            popToRoot()
        }
    }

    /// After a successful file-server add: refresh the list and pop to root. Saving already routed
    /// the new source (`SMBAddServerModel.save`, `WebDAVAddServerModel.save`).
    private func handleAddedFileServer() {
        Task {
            await viewModel.refresh()
            popToRoot()
        }
    }
}

#if !os(tvOS)
/// The iPhone Add-Server task as its OWN page sheet (handoff option #1): a self-contained
/// `NavigationStack` from the choose-type step, with a Cancel that aborts the whole task. Each sign-in
/// step pushes INSIDE this sheet with a back chevron. iPad doesn't use this — there Settings is already a
/// form sheet, so the task pushes within it (no stacked sheets, per the Modality HIG).
private struct AddServerFlow: View {
    let app: AppModel
    var onSignedIn: () -> Void
    var onAdded: () -> Void
    /// Explicit close (the presenter flips its `isPresented` state) instead of `@Environment(\.dismiss)`:
    /// reading `dismiss` in the view that owns a `NavigationStack` re-renders it on every push —
    /// `DismissAction`'s identity tracks the navigation state — which rebuilt the stack and looped the
    /// render graph forever (the add-SMB freeze; see `SettingsDoneButton` for the tvOS/iPad twin).
    var onClose: () -> Void

    var body: some View {
        NavigationStack {
            AddServerChooseView()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { onClose() }
                    }
                }
                .addServerDestinations(
                    app: app, onSignedIn: { onSignedIn(); onClose() }, onAdded: { onAdded(); onClose() })
        }
        .presentationBackground(BackgroundField.style)
    }
}
#endif

/// The iPad modal's Done button as a LEAF view so IT owns the `\.dismiss` read. `DismissAction`'s
/// identity changes with the navigation state, so a view that both reads `dismiss` and owns a
/// `NavigationStack` re-renders (and rebuilds the stack) on every push — an infinite render loop
/// that froze the tvOS add-SMB flow with the main thread pegged (diagnosed via `Self._printChanges()`:
/// 27k consecutive `SettingsView: _dismiss changed` evaluations). Isolated here, only this button
/// re-renders when the dismiss action changes.
private struct SettingsDoneButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button("Done") { dismiss() }
    }
}

/// Pure, previewable presentation of the settings root: the Servers, Playback, and Storage sections.
/// Holds no view model — the parent maps VM state into plain row data + callbacks, so this renders
/// in a `#Preview` with mock data (the real screen, minus the network).
struct SettingsContentView<Storage: View>: View {
    let jellyfinServers: [JellyfinServerRow]
    let fileServers: [FileServerRow]
    var signedOutJellyfinServers: [SignedOutServerRow] = []
    var onSignInSignedOut: (SignedOutServerRow) -> Void = { _ in }
    var onRemoveSignedOut: (ServerID) -> Void = { _ in }
    let onAddServer: () -> Void
    @ViewBuilder var storage: Storage

    var body: some View {
        SettingsScaffold {
            SettingsGroup(title: "Servers") {
                ForEach(jellyfinServers) { server in
                    NavigationLink(value: SettingsView.Route.server(server.session)) {
                        SettingsRow(
                            image: "JellyfinGlyph",
                            title: server.title,
                            subtitle: SettingsRow.serverSubtitle(full: server.subtitle, short: server.shortSubtitle)
                        )
                    }
                    .accessibilityHint("Opens server settings")
                }
                ForEach(signedOutJellyfinServers) { server in
                    SignedOutServerButton(server: server, onSignIn: onSignInSignedOut, onRemove: onRemoveSignedOut)
                }
                ForEach(fileServers) { row in
                    NavigationLink(value: SettingsView.Route.fileServer(row.ref)) {
                        SettingsRow(systemImage: row.systemImage, title: row.title, subtitle: row.subtitle)
                    }
                    .accessibilityHint("Opens server settings")
                }
                SettingsButton(systemImage: "plus", title: "Add Server", action: onAddServer)
            }

            SettingsGroup(title: "General") {
                NavigationLink(value: SettingsView.Route.playback) {
                    SettingsRow(systemImage: "play.rectangle", title: TrackPreferences.title)
                }
                NavigationLink(value: SettingsView.Route.subtitles) {
                    SettingsRow(systemImage: "captions.bubble", title: "Subtitles")
                }
            }

            storage

            SettingsGroup(title: "About") {
                NavigationLink(value: SettingsView.Route.about) {
                    SettingsRow(systemImage: "info.circle", title: "About Parallax")
                }
                // Ships in Release on purpose: the crashes this exists to explain happen on devices no
                // debugger is attached to. See `DiagnosticsView`.
                NavigationLink(value: SettingsView.Route.diagnostics) {
                    SettingsRow(systemImage: "stethoscope", title: "Diagnostics")
                }
            }
        }
    }
}

#if DEBUG
private struct SettingsRootPreview: View {
    var body: some View {
        SettingsContentView(
            jellyfinServers: [
                JellyfinServerRow(session: Session(
                    id: ServerID(rawValue: "1"),
                    data: JellyfinServerData(
                        serverURL: URL(string: "https://jellyfin.example.lan")!,
                        serverName: "home-jellyfin",
                        user: UserSnapshot(id: "u", name: "admin", serverLastUpdatedAt: nil)
                    ),
                    accessToken: ""
                )),
            ],
            fileServers: [
                .init(ref: FileServerRef(id: ServerID(rawValue: "s1"), data: .smb(SMBServerData(host: "mynas.local", username: "", domain: "", shares: ["Media"])))),
                .init(ref: FileServerRef(id: ServerID(rawValue: "s2"), data: .smb(SMBServerData(host: "nas2.local", username: "", domain: "", shares: ["Media", "TV"])))),
            ],
            // A server with no usable sign-in (token lost from the Keychain, or revoked by the
            // server): must render between the live Jellyfin and SMB rows, visibly marked, never
            // ghost out of the list.
            signedOutJellyfinServers: [
                PersistedServer(
                    id: ServerID(rawValue: "ghost"),
                    kind: .jellyfin(JellyfinServerData(
                        serverURL: URL(string: "https://nas.example.lan:8096")!,
                        serverName: "old-jellyfin",
                        user: UserSnapshot(id: "u", name: "alice", serverLastUpdatedAt: nil)
                    ))
                ),
            ].compactMap { SignedOutServerRow($0) },
            onAddServer: {},
            storage: {
                SettingsGroup(
                    title: "Storage",
                    footer: "Cached artwork and thumbnails. Clearing won’t remove anything from your sources."
                ) {
                    SettingsButton(
                        systemImage: "photo.on.rectangle", title: "Clear Thumbnail Cache", value: "7.7 MB",
                        role: .destructive
                    ) {}
                }
            }
        )
        .screenFloor()
    }
}

#if os(tvOS)
#Preview("Settings · root (tvOS)", traits: .fixedLayout(width: 1920, height: 1080)) { SettingsRootPreview() }
#else
#Preview("Settings · root (iOS)", traits: .fixedLayout(width: 540, height: 980)) { SettingsRootPreview() }
#endif
#endif
