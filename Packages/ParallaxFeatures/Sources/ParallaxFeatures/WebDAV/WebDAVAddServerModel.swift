import Foundation
import Observation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin

/// The add-WebDAV-server flow: an address and an account, validated by listing the folders at the
/// address, then a pick of which folders become libraries, then the save.
@Observable
@MainActor
public final class WebDAVAddServerModel {
    /// As typed. Without a scheme it is HTTPS.
    public var address = ""
    public var username = ""
    public var password = ""
    public private(set) var connectionError: String?
    public private(set) var isConnecting = false
    /// What the address listed, for the folder picker.
    public private(set) var discoveredFolders: [OfferedShare] = []
    /// Drives the pushed folder picker.
    public var showFolderSelector = false
    public private(set) var selectedFolders: Set<String> = []
    public private(set) var isSaving = false
    public private(set) var saveError: String?

    public var canConnect: Bool { Self.url(from: address) != nil && !isConnecting }
    /// The footer under the address: what to type, or, for plain http, that the password crosses
    /// the network unencrypted on every request.
    public var serverFooter: String {
        Self.url(from: address)?.scheme == "http"
            ? "This address uses http, so the password crosses the network unencrypted."
            : "The address of the folder to open. Without https:// or http://, https is used."
    }

    /// The form's one button: Connect, or Cancel while connecting.
    public var primaryTitle: String { isConnecting ? "Cancel" : "Connect" }
    /// Off only while idle with no address: never while connecting, where it is the way out.
    public var isPrimaryEnabled: Bool { isConnecting || canConnect }

    public func primaryAction() {
        if isConnecting { cancelConnect() } else { connect() }
    }

    /// The return key on the last field: connects when the form is complete.
    public func submitIfReady() {
        guard canConnect else { return }
        connect()
    }

    public var folderRows: [ShareRow] { ShareRow.rows(live: discoveredFolders, picked: selectedFolders) }
    public var addButtonTitle: String { ShareRow.addTitle(picked: selectedFolders.count, noun: "folder") }
    public var canSave: Bool { !selectedFolders.isEmpty && !isSaving }

    private let offered: @Sendable (FileServerData, String) async throws -> [OfferedShare]
    private let serverStore: ServerStore
    private let clock: any Clock<Duration>
    private let onSaved: () async -> Void
    /// The validated address, kept from the connect that listed the folders for the save.
    private var connected: WebDAVServerData?
    private var connectTask: Task<Void, Never>?
    /// Failsafe over the whole attempt, as `SMBAddServerModel` keeps one.
    private var watchdogTask: Task<Void, Never>?

    init(
        offered: @escaping @Sendable (FileServerData, String) async throws -> [OfferedShare],
        serverStore: ServerStore,
        clock: any Clock<Duration>,
        onSaved: @escaping () async -> Void
    ) {
        self.offered = offered
        self.serverStore = serverStore
        self.clock = clock
        self.onSaved = onSaved
    }

    /// The address as a URL the app connects to and files the server under: HTTPS when no scheme
    /// is typed, only HTTP or HTTPS with a host, the scheme and host in lowercase, and the path
    /// ending in a slash. A user name, password, query or fragment typed into it is dropped, so a
    /// password never lands in the saved address and one folder is one server however it is typed.
    nonisolated static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let typed = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard var components = URLComponents(string: typed), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty else { return nil }
        components.scheme = scheme
        components.host = host.lowercased()
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        if !components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath += "/" }
        return components.url
    }

    public func connect() {
        guard let url = Self.url(from: address) else { return }
        let server = WebDAVServerData(
            address: url, username: username.trimmingCharacters(in: .whitespaces), folders: [])
        let host = url.host() ?? url.absoluteString
        connectionError = nil
        isConnecting = true
        connectTask?.cancel()
        connectTask = Task { [offered, password] in
            do {
                let folders = try await offered(.webdav(server), password)
                guard !Task.isCancelled else { return }
                guard !folders.isEmpty else {
                    connectionError = "\(host) has no folders to add."
                    finishConnecting()
                    return
                }
                connected = server
                discoveredFolders = ShareRow.byName(folders)
                selectedFolders = []
                saveError = nil
                showFolderSelector = true
            } catch {
                guard !Task.isCancelled else { return }
                connectionError = Self.message(for: error, host: host)
            }
            finishConnecting()
        }
        watchdogTask?.cancel()
        watchdogTask = Task { [clock] in
            try? await clock.sleep(for: signInTimeLimit)
            guard !Task.isCancelled, isConnecting else { return }
            connectTask?.cancel()
            connectTask = nil
            isConnecting = false
            connectionError = "Timed out. Check the address and try again."
        }
    }

    public func cancelConnect() {
        connectTask?.cancel()
        connectTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        isConnecting = false
    }

    public func toggleFolder(_ name: String) {
        if selectedFolders.contains(name) { selectedFolders.remove(name) } else { selectedFolders.insert(name) }
    }

    /// Saves the server with the picked folders and re-routes. Returns whether it saved.
    public func save() async -> Bool {
        guard let connected, canSave else { return false }
        isSaving = true
        saveError = nil
        do {
            try await serverStore.addFileServer(
                .webdav(WebDAVServerData(
                    address: connected.address, username: connected.username, folders: selectedFolders.sorted())),
                password: password)
        } catch {
            saveError = "Couldn't save the folders. Try again."
            isSaving = false
            return false
        }
        await onSaved()
        return true
    }

    /// Never echoes the password.
    static func message(for error: Error, host: String) -> String {
        switch FileSource.mapShareListError(error, host: host) {
        case .auth: "\(host) rejected that user name or password."
        case .source(.notWebDAV): "\(host) isn't a WebDAV server. Check the address."
        case .source(.unsupportedSignIn(let scheme)): "\(host) asks for \(scheme) sign-in, which Parallax doesn't support."
        case .source(.untrustedCertificate): "\(host)'s certificate isn't trusted by this device."
        case .source(.notFound): "There's no folder at that address on \(host). Check the address."
        case .source(.permissionDenied): "\(host) accepted the sign-in but denied access for this account."
        default: "Couldn't connect to \(host). Check the address."
        }
    }

    private func finishConnecting() {
        isConnecting = false
        watchdogTask?.cancel()
    }
}
