import SwiftUI
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxFeatures

/// A file server's settings detail (handoff 3i) — pushed from a server row in `SettingsView`.
/// Shows the server's identity header and connection address, then a live share toggle list
/// (`FileServerSettingsModel`): on appear it lists the shares, pre-checking the persisted ones, and
/// each toggle persists + rebuilds the sidebar. A Remove action drops the server entirely.
struct FileServerSettingsView: View {
    let ref: FileServerRef
    /// The shared settings view model (same instance the server-list root holds), refreshed after a
    /// removal so its `fileServers` list drops the row — see `removeServer()`.
    let vm: SettingsViewModel
    let app: AppModel
    /// Pops this page. Not `\.dismiss`: a view that reads it and owns a `navigationDestination`
    /// re-renders on every change to it, and the pushed page's `tvHidesTabSidebar` changes it on
    /// every pass, so the push loops the render graph forever on tvOS.
    let onRemoved: () -> Void

    @State private var model: FileServerSettingsModel

    init(ref: FileServerRef, vm: SettingsViewModel, app: AppModel, onRemoved: @escaping () -> Void) {
        self.ref = ref
        self.vm = vm
        self.app = app
        self.onRemoved = onRemoved
        _model = State(initialValue: app.makeFileServerSettings(id: ref.id, data: ref.data))
    }

    @State private var isConfirmingRemove = false
    @State private var barTitle = BarTitleReveal()
    /// Drives the pushed password-recovery form (same `navigationDestination(isPresented:)` idiom
    /// the add-server form uses for its share picker).
    @State private var isEnteringPassword = false


    // MARK: - tvOS focus

    /// Which of the shares group's rows holds focus: a share row, keyed by share name, or the
    /// failure state's Retry button. Driven PROGRAMMATICALLY when the load settles (see
    /// `relocateFocus`) — while shares load, "Remove Server" is the screen's ONLY focusable row, so
    /// focus parks at the bottom and the rows that appear above it get nothing. Unused on iOS: the
    /// rows bind through `tvFocused`, which is a no-op there.
    @FocusState private var focus: FileServerSettingsModel.ShareFocusTarget?

    // MARK: - Derived

    private var connectionPill: StatusPillData {
        let led: Color = switch model.connection {
        case .connecting: Color.tertiaryLabel
        case .failed: Color.destructive
        case .connected: Color.ok
        }
        return StatusPillData(lead: .led(led), text: model.connection.text)
    }

    // MARK: - Body

    var body: some View {
        SettingsScaffold(showsBrand: false) {
            SettingsGroup(title: "Connection") {
                SettingsRow(
                    systemImage: ref.data.systemImage,
                    title: "Address",
                    value: model.addressText
                )
            }

            sharesSection

            SettingsGroup {
                SettingsButton(systemImage: "trash", title: "Remove Server", role: .destructive) {
                    isConfirmingRemove = true
                }
            }
        } header: {
            ServerIdentityHero(
                systemImage: ref.data.systemImage,
                name: model.title,
                meta: model.heroMeta,
                pills: [
                    connectionPill,
                    StatusPillData(lead: .symbol("person"), text: model.accountText),
                ]
            )
            .barTitleHeader(barTitle)
        }
        .barTitle(model.title, after: barTitle)
        #if os(tvOS)
        // A load that lands replaces the row that held focus. This runs on the rendered side,
        // once SwiftUI has committed the new rows: a `@FocusState` write with no bound view yet
        // is dropped.
        .onChange(of: model.loadState) {
            relocateFocus(to: model.focusTarget)
        }
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await model.loadShares()
        }
        .confirmationDialog(
            "Remove this server?",
            isPresented: $isConfirmingRemove,
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { Task { await removeServer() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.removeMessage)
        }
        .navigationDestination(isPresented: $isEnteringPassword) {
            FilePasswordRecoveryView(app: app, id: ref.id, data: ref.data) {
                isEnteringPassword = false
                // The password is live again — re-run the share load that failed.
                Task { await model.loadShares() }
            }
            .tvHidesTabSidebar()
        }
    }

    // MARK: - Shares section

    @ViewBuilder
    private var sharesSection: some View {
        SettingsGroup(title: model.sharesTitle, footer: model.sharesFooter) {
            switch model.loadState {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity)

            case .failed(let message, let offersPasswordRecovery):
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.secondaryLabel)
                SettingsButton(systemImage: "arrow.clockwise", title: RetryWords.title) {
                    Task { await model.loadShares() }
                }
                .tvFocused($focus, equals: .retry)
                if offersPasswordRecovery {
                    // In-place recovery instead of the old remove-and-re-add dead end: the row
                    // already knows the host, account and shares — only the secret is missing.
                    SettingsButton(systemImage: "key", title: "Enter Password…") { isEnteringPassword = true }
                }

            case .loaded:
                loadedShares
            }
        }
    }

    /// The live shares, then any enabled-but-absent share (removed or renamed server-side) as an
    /// "unavailable" row the user can switch OFF to drop the now-dead library.
    @ViewBuilder
    private var loadedShares: some View {
        if let empty = model.emptyText {
            Text(empty).foregroundStyle(Color.secondaryLabel)
        } else {
            ForEach(model.rows) { row in
                LibraryToggle(row: row) { model.toggle(row.name) }
                    .tvFocused($focus, equals: .row(row.name))
            }
        }
    }

    // MARK: - Logic

    /// Move focus into the shares group once its rows exist. Required, not decorative: while the load
    /// runs the screen's only focusable view is the bottom "Remove Server" row, so focus parks there
    /// and the rows that appear ABOVE it inherit nothing — DOWN is a dead press and the list is only
    /// reachable by pressing UP. A declarative `prefersDefaultFocus`/`resetFocus` can't fix that (both
    /// only re-resolve WITHIN a scope that already holds focus), so the move is explicit. Deferred a
    /// runloop for the same reason as `HomeHeroCarousel`'s hero grab: even triggered from `.onChange`
    /// (the rendered side), the write still needs to land AFTER SwiftUI finishes
    /// committing this transaction's view updates, not synchronously inside the callback.
    private func relocateFocus(to target: FileServerSettingsModel.ShareFocusTarget?) {
        guard let target else { return }
        Task { @MainActor in focus = target }
    }

    /// Removes the server, then refreshes the shared settings list so the row goes with it (a list
    /// that isn't refreshed keeps a ghost row until the panel is reopened). Always pop after: if
    /// it was the last source the router tears the panel down (a no-op pop); otherwise this pops off
    /// the detail page of a server that no longer exists.
    private func removeServer() async {
        await model.remove()
        await vm.refresh()
        onRemoved()
    }
}
