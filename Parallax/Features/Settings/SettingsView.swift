import SwiftUI
import ParallaxCore
import ParallaxJellyfin
import ParallaxFeatures

/// The app's settings surface — the server list plus the add-server → sign-in flow, so server
/// management lives in one place. Shown two ways: a centered form sheet on iPad (from the sidebar
/// footer; `isModal` adds a Done button), and an inline tab on iPhone and tvOS (the tab bar is the exit).
///
/// Layout + visual language come from `SettingsScaffold` (two-column brand-left on tvOS, brand-top on
/// iPad/iPhone) and `SettingsGroup`/`SettingsListRow` (the inset-grouped card idiom from the redesign
/// handoff). The view itself is the VM-wiring shell; `SettingsContentView` is the pure, previewable
/// presentation.
///
/// The iPad sheet is presented from the stable `RootView`, above `RootTabView`'s `.id(activeServerID)`
/// remount, so switching or adding a server (which re-points the router) doesn't tear the panel down.
struct SettingsView: View {
    /// Presented modally as a sheet (iPad) vs. embedded as a tab (iPhone / tvOS). Modal gets a Done
    /// button to dismiss; the tab relies on the tab bar as its exit.
    var isModal: Bool = false

    @Environment(AppModel.self) private var app
    @State private var viewModel: SettingsViewModel?
    @State private var path: [Route] = []
    /// iPhone only: the Add-Server task presents as its OWN page sheet (option #1 / Modality HIG —
    /// Settings is a tab there, not a sheet, so a fresh sheet with a Cancel is correct). iPad pushes the
    /// task within the existing form sheet (no stacked sheets); tvOS pushes full-screen.
    @State private var presentingAddServer = false

    /// Pushed leaves of the settings stack. A server row drills into its detail; `Add Server` opens the
    /// choose-type step, which pushes the matching sign-in form — all inside this stack, so the whole
    /// add task is literally part of Settings.
    enum Route: Hashable {
        case server(Session)
        case fileServer(FileServerRef)
        case addServerChoose
        case addJellyfin
        /// Re-authenticating an existing, signed-out server; payload is its address to pre-fill.
        case signInAgain(String)
        case addSMB
        case addWebDAV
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

    var body: some View {
        NavigationStack(path: $path) {
            root
                // tvOS omits the in-content title — the sidebar's "Settings" tab label already names the
                // screen, so a title at the top of the content just duplicates it.
                #if !os(tvOS)
                .navigationTitle("Settings")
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
                }
                #if !os(tvOS)
                .sheet(isPresented: $presentingAddServer) {
                    if let viewModel {
                        AddServerFlow(
                            onAddedJellyfin: { Task { await viewModel.didAddServer() } },
                            onAddedFileServer: { Task { await viewModel.refresh() } },
                            onClose: { presentingAddServer = false }
                        )
                    }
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
        .task {
            if viewModel == nil {
                viewModel = SettingsViewModel(app: app)
            }
            await viewModel?.refresh()
        }
    }

    @ViewBuilder
    private func destination(for route: Route) -> some View {
        routeContent(for: route)
            .tvHidesTabSidebar()
    }

    @ViewBuilder
    private func routeContent(for route: Route) -> some View {
        switch route {
        case .server(let session):
            if let vm = viewModel {
                ServerSettingsView(session: session, vm: vm, app: app, onRemoved: { path = [] })
            }
        case .fileServer(let ref):
            if let vm = viewModel {
                FileServerSettingsView(ref: ref, vm: vm, app: app, onRemoved: { path = [] })
            }
        case .addServerChoose:
            AddServerChooseView(
                onChooseJellyfin: { path.append(.addJellyfin) },
                onChooseSMB: { path.append(.addSMB) },
                onChooseWebDAV: { path.append(.addWebDAV) }
            )
        case .addJellyfin:
            LoginView(onSignedIn: { handleAddedServer() })
                .navigationTitle("Add Jellyfin Server")
                #if !os(tvOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        case .signInAgain(let serverURL):
            // Same form as adding a server — the persisted row is replaced in place on success
            // (deterministic server id) — but with the address already filled, because we know it.
            // Making someone retype a URL the app is literally displaying on the row above is the
            // kind of small cruelty that turns a 2-tap recovery into a hunt through router settings.
            LoginView(prefilledServerURL: serverURL, onSignedIn: { handleAddedServer() })
                .navigationTitle("Sign In Again")
                #if !os(tvOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        case .addSMB:
            SMBLoginView(app: app, onAdded: { handleAddedFileServer() })
                .navigationTitle("Add SMB Server")
                #if !os(tvOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        case .addWebDAV:
            WebDAVLoginView(app: app, onAdded: { handleAddedFileServer() })
                .navigationTitle("Add WebDAV Server")
                #if !os(tvOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        case .subtitles:
            SubtitleSettingsView()
        case .about:
            AboutView()
        case .license(let entry):
            LicenseTextView(entry: entry)
        case .diagnostics:
            DiagnosticsView(app: app)
        case .diagnosticsSession(let session):
            DiagnosticsSessionView(session: session)
        case .diagnosticsHandoff:
            #if os(tvOS)
            DiagnosticsHandoffView(app: app)
            #else
            EmptyView()
            #endif
        }
    }

    @ViewBuilder
    private var root: some View {
        if let vm = viewModel {
            SettingsContentView(
                jellyfinServers: vm.sessions.map {
                    SettingsJellyfinRow(id: $0.id, name: $0.serverName, host: $0.displayHost)
                },
                fileServers: Self.fileServerRows(vm.fileServers),
                signedOutJellyfinServers: Self.signedOutRows(vm.signedOutServers),
                signOutError: vm.signOutErrorMessage,
                onSelectJellyfin: { id in
                    if let session = vm.sessions.first(where: { $0.id == id }) {
                        path.append(.server(session))
                    }
                },
                onSelectFileServer: { ref in path.append(.fileServer(ref)) },
                onSignInSignedOut: { server in path.append(.signInAgain(server.serverURL)) },
                onRemoveSignedOut: { id in Task { await vm.removeSignedOutServer(id) } },
                onAddServer: {
                    // iPad (Settings IS a form sheet) and tvOS push the task in place; iPhone presents it
                    // as its own page sheet so Cancel aborts the whole flow in one tap (option #1).
                    #if os(tvOS)
                    path.append(.addServerChoose)
                    #else
                    if isModal { path.append(.addServerChoose) } else { presentingAddServer = true }
                    #endif
                },
                onSelectSubtitles: { path.append(.subtitles) },
                onSelectAbout: { path.append(.about) },
                onSelectDiagnostics: { path.append(.diagnostics) },
                storage: { ThumbnailCacheCard(app: app) }
            )
        } else {
            ScrollView { ServerListLoadingSkeleton() }
                .scrollDisabled(true)
        }
    }

    /// Maps each signed-out `.jellyfin` `PersistedServer` (row survived; its token was lost from the
    /// Keychain or rejected by the server) to a display row so it stays visible and actionable
    /// instead of ghosting in UserDefaults.
    static func signedOutRows(_ servers: [PersistedServer]) -> [SignedOutServerRow] {
        servers.compactMap { SignedOutServerRow($0) }
    }

    /// Maps each file server `PersistedServer` to a display row, one row per server.
    static func fileServerRows(_ servers: [PersistedServer]) -> [SettingsFileServerRow] {
        servers.compactMap { server in
            guard let data = server.kind.fileServer else { return nil }
            return SettingsFileServerRow(ref: FileServerRef(id: server.id, data: data))
        }
    }

    /// After the pushed `LoginView` signs in: re-point the router at the now-active server, then pop
    /// back to the list so the new server is visible.
    private func handleAddedServer() {
        Task {
            await viewModel?.didAddServer()
            path = []
        }
    }

    /// After a successful file-server add: refresh the list and pop to root. Saving already routed
    /// the new source (`SMBAddServerModel.save`, `WebDAVAddServerModel.save`).
    private func handleAddedFileServer() {
        Task {
            await viewModel?.refresh()
            path = []
        }
    }
}

#if !os(tvOS)
/// The iPhone Add-Server task as its OWN page sheet (handoff option #1): a self-contained
/// `NavigationStack` from the choose-type step, with a Cancel that aborts the whole task. Each sign-in
/// step pushes INSIDE this sheet with a back chevron. iPad doesn't use this — there Settings is already a
/// form sheet, so the task pushes within it (no stacked sheets, per the Modality HIG).
private struct AddServerFlow: View {
    @Environment(AppModel.self) private var app
    var onAddedJellyfin: () -> Void
    var onAddedFileServer: () -> Void
    /// Explicit close (the presenter flips its `isPresented` state) instead of `@Environment(\.dismiss)`:
    /// reading `dismiss` in the view that owns a `NavigationStack` re-renders it on every push —
    /// `DismissAction`'s identity tracks the navigation state — which rebuilt the stack and looped the
    /// render graph forever (the add-SMB freeze; see `SettingsDoneButton` for the tvOS/iPad twin).
    var onClose: () -> Void

    @State private var path: [SettingsView.Route] = []

    var body: some View {
        NavigationStack(path: $path) {
            AddServerChooseView(
                onChooseJellyfin: { path.append(.addJellyfin) },
                onChooseSMB: { path.append(.addSMB) },
                onChooseWebDAV: { path.append(.addWebDAV) }
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onClose() }
                }
            }
            .navigationDestination(for: SettingsView.Route.self) { route in
                switch route {
                case .addJellyfin:
                    LoginView(onSignedIn: { onAddedJellyfin(); onClose() })
                        .navigationTitle("Jellyfin")
                        .navigationBarTitleDisplayMode(.inline)
                case .addSMB:
                    SMBLoginView(app: app, onAdded: { onAddedFileServer(); onClose() })
                        .navigationTitle("Network Share")
                        .navigationBarTitleDisplayMode(.inline)
                case .addWebDAV:
                    WebDAVLoginView(app: app, onAdded: { onAddedFileServer(); onClose() })
                        .navigationTitle("WebDAV")
                        .navigationBarTitleDisplayMode(.inline)
                default:
                    EmptyView()
                }
            }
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

/// A Jellyfin server row's display data (top-level, so it doesn't depend on `SettingsContentView`'s
/// generic `Storage` parameter).
struct SettingsJellyfinRow: Identifiable {
    let id: ServerID
    let name: String
    let host: String
}

/// An SMB server's row data — one row per persisted server (one server per host).
struct SettingsFileServerRow: Identifiable {
    let ref: FileServerRef
    var id: ServerID { ref.id }
    var host: String { ref.data.host }
    /// Row meta line: "SMB · N shares", "WebDAV · N folders".
    var meta: String { ref.data.meta }
}

/// Pure, previewable presentation of the settings root: the Servers, Playback, and Storage sections.
/// Holds no view model — the parent maps VM state into plain row data + callbacks, so this renders
/// in a `#Preview` with mock data (the real screen, minus the network).
struct SettingsContentView<Storage: View>: View {
    let jellyfinServers: [SettingsJellyfinRow]
    let fileServers: [SettingsFileServerRow]
    var signedOutJellyfinServers: [SignedOutServerRow] = []
    var signOutError: String? = nil
    let onSelectJellyfin: (ServerID) -> Void
    let onSelectFileServer: (FileServerRef) -> Void
    var onSignInSignedOut: (SignedOutServerRow) -> Void = { _ in }
    var onRemoveSignedOut: (ServerID) -> Void = { _ in }
    let onAddServer: () -> Void
    let onSelectSubtitles: () -> Void
    var onSelectAbout: () -> Void = {}
    var onSelectDiagnostics: () -> Void = {}
    @ViewBuilder var storage: Storage

    var body: some View {
        // The redesign root is a plain inset-grouped list under the "Settings" nav title — no brand
        // lockup (that's the logged-out Connect flow's identity, not the signed-in settings root).
        SettingsScaffold(showsBrand: false) {
            serversSection
            playbackSection
            storage
            aboutSection
            if let signOutError {
                Text(signOutError)
                    .font(.footnote)
                    .foregroundStyle(Color.destructive)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SettingsMetrics.headerInset)
            }
        }
    }

    private var serversSection: some View {
        SettingsGroup(title: "Servers") {
            ForEach(jellyfinServers) { server in
                Button { onSelectJellyfin(server.id) } label: {
                    SettingsRowLabel(
                        image: "JellyfinGlyph",
                        iconSize: 22,
                        title: server.name,
                        subtitle: "Jellyfin · \(server.host)",
                        accessory: .chevron
                    )
                }
                .tvListRowButton()
                .accessibilityHint("Opens server settings")
            }
            ForEach(signedOutJellyfinServers) { server in
                SignedOutServerButton(
                    server: server,
                    onSignIn: onSignInSignedOut,
                    onRemove: onRemoveSignedOut
                )
            }
            ForEach(fileServers) { row in
                Button { onSelectFileServer(row.ref) } label: {
                    SettingsRowLabel(
                        systemImage: row.ref.data.systemImage,
                        iconSize: 22,
                        title: row.host,
                        subtitle: row.meta,
                        accessory: .chevron
                    )
                }
                .tvListRowButton()
                .accessibilityHint("Opens server settings")
            }
            Button { onAddServer() } label: {
                SettingsRowLabel(systemImage: "plus", title: "Add Server", isAccent: true)
            }
            .tvListRowButton()
        }
    }

    private var playbackSection: some View {
        SettingsGroup(title: "Playback") {
            SettingsListRow(systemImage: "captions.bubble", title: "Subtitles",
                            accessory: .chevron, action: onSelectSubtitles)
            // Unreleased menus: Debug builds only until the features ship.
            #if DEBUG
            SettingsListRow(systemImage: "film", title: "Video", accessory: .soon)
            SettingsListRow(systemImage: "waveform", title: "Audio", accessory: .soon)
            #endif
        }
    }

    private var aboutSection: some View {
        SettingsGroup(title: "About") {
            SettingsListRow(systemImage: "info.circle", title: "About Parallax",
                            accessory: .chevron, action: onSelectAbout)
            // Ships in Release on purpose: the crashes this exists to explain happen on devices no
            // debugger is attached to. See `DiagnosticsView`.
            SettingsListRow(systemImage: "stethoscope", title: "Diagnostics",
                            accessory: .chevron, action: onSelectDiagnostics)
        }
    }
}

#if DEBUG
private struct SettingsRootPreview: View {
    var body: some View {
        SettingsContentView(
            jellyfinServers: [
                .init(id: ServerID(rawValue: "1"), name: "home-jellyfin", host: "jellyfin.example.lan"),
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
            onSelectJellyfin: { _ in },
            onSelectFileServer: { _ in },
            onAddServer: {},
            onSelectSubtitles: {},
            storage: {
                SettingsGroup(
                    title: "Storage",
                    footer: "Cached artwork and thumbnails. Clearing won’t remove anything from your sources."
                ) {
                    SettingsListRow(systemImage: "photo.on.rectangle", title: "Thumbnail Cache", value: "7.7 MB")
                }
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenFloor()
    }
}

#if os(tvOS)
#Preview("Settings · root (tvOS)", traits: .fixedLayout(width: 1920, height: 1080)) { SettingsRootPreview() }
#else
#Preview("Settings · root (iOS)", traits: .fixedLayout(width: 540, height: 980)) { SettingsRootPreview() }
#endif
#endif
