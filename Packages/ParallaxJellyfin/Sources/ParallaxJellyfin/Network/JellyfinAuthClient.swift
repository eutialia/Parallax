import Foundation
import Get
import JellyfinAPI
import ParallaxCore

/// A narrow protocol over what `SessionManager` and `ServerStore` need from a Jellyfin
/// server connection. Implementations:
///   - `DefaultJellyfinAuthClient` (production, wraps a real `JellyfinClient`)
///   - `FakeJellyfinAuthClient` (tests, programmable canned responses)
public protocol JellyfinAuthClient: Sendable {
    /// Authenticate with username + password.
    func signIn(username: String, password: String) async throws -> AuthenticationResult
    /// Authenticate with a Quick Connect secret surfaced by `quickConnectEvents()`.
    func signIn(quickConnectSecret: String) async throws -> AuthenticationResult
    /// Revoke the access token server-side (best-effort; a 401/offline state is tolerated).
    func signOut(accessToken: String) async throws
    /// Fetch unauthenticated server info (name, id, version) for display and serverID resolution.
    func fetchPublicSystemInfo() async throws -> PublicSystemInfo
    /// Stream Quick Connect lifecycle events — the code to show the user, then the approved secret.
    func quickConnectEvents() -> AsyncThrowingStream<QuickConnect.Event, Error>
}

public extension JellyfinAuthClient {
    /// The server's version string from the public-info endpoint, decoupled from the SDK's
    /// `PublicSystemInfo` so app-target callers (e.g. the server-detail screen) don't import `JellyfinAPI`.
    /// A thrown call doubles as the offline signal — there's no live status stream, so a successful fetch
    /// IS the point-in-time "reachable" proof.
    func serverVersion() async throws -> String? {
        try await fetchPublicSystemInfo().version
    }
}

public final class DefaultJellyfinAuthClient: JellyfinAuthClient, Sendable {
    private let serverURL: URL
    private let identity: DeviceIdentity
    /// The transport every request runs on, as for `DefaultJellyfinLibraryClient`.
    private let sessionConfiguration: URLSessionConfiguration
    /// Paces the Quick Connect poll.
    private let clock: any Clock<Duration>

    public init(
        serverURL: URL,
        identity: DeviceIdentity,
        sessionConfiguration: URLSessionConfiguration = .default,
        clock: any Clock<Duration>
    ) {
        self.serverURL = serverURL
        self.identity = identity
        self.sessionConfiguration = sessionConfiguration
        self.clock = clock
    }

    private func newClient(accessToken: String? = nil) -> ShieldedJellyfinClient {
        let config = JellyfinClient.Configuration(
            url: serverURL,
            accessToken: accessToken,
            client: identity.client,
            deviceName: identity.deviceName,
            deviceID: identity.deviceID,
            version: identity.version
        )
        return ShieldedJellyfinClient(JellyfinClient(configuration: config, sessionConfiguration: sessionConfiguration))
    }

    public func signIn(username: String, password: String) async throws -> AuthenticationResult {
        try await newClient().signIn(username: username, password: password)
    }

    public func signIn(quickConnectSecret: String) async throws -> AuthenticationResult {
        try await newClient().signIn(quickConnectSecret: quickConnectSecret)
    }

    /// Ends the token's session, as Jellyfin's own clients sign out. The SDK's `signOut()` revokes
    /// the token as an API key instead, which only an administrator may do: anyone else is answered
    /// 403 and keeps a live token.
    public func signOut(accessToken: String) async throws {
        try await newClient(accessToken: accessToken).send(Paths.reportSessionEnded)
    }

    public func fetchPublicSystemInfo() async throws -> PublicSystemInfo {
        let request = Paths.getPublicSystemInfo
        let response = try await newClient().send(request)
        return response.value
    }

    /// Runs the Quick Connect handshake over the SDK's own endpoints (`Paths.initiateQuickConnect`
    /// / `Paths.getQuickConnectState`), which is exactly what `JellyfinClient.quickConnect.connect()`
    /// does, with the failures typed, since we own the loop.
    ///
    /// The SDK's helper signals a spent budget with an internal error a caller can only recognise
    /// by its description, so owning the loop is what lets an expiry be thrown as
    /// `AppError.auth(.quickConnectExpired)`. Quick Connect asks for no credential, so a 401 on
    /// either call is the server saying the feature is off (`AppError.auth(.quickConnectDisabled)`),
    /// never a wrong password.
    public func quickConnectEvents() -> AsyncThrowingStream<QuickConnect.Event, Error> {
        let client = newClient()
        let clock = clock
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Self.runQuickConnect(client: client, clock: clock) { event in
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    // A cancelled run isn't a failure — finish cleanly and let the caller read
                    // `Task.isCancelled` to tell "torn down" from "the server gave up".
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The SDK helper's own pace: a poll every 5 s, 200 of them.
    private static let pollInterval: Duration = .seconds(5)
    private static let maxPolls = 200

    private static func runQuickConnect(
        client: ShieldedJellyfinClient,
        clock: any Clock<Duration>,
        yield: (QuickConnect.Event) -> Void
    ) async throws {
        let initiated = try await quickConnectCall { try await client.send(Paths.initiateQuickConnect).value }
        guard let secret = initiated.secret, let code = initiated.code else {
            // The server accepted the request but named no code, so there is nothing to show and
            // nothing to poll. Not an auth verdict — the pairing never got off the ground.
            throw AppError.unexpected("Jellyfin Quick Connect: server returned no pairing code", underlying: nil)
        }

        yield(.polling(code: code))

        for _ in 0 ..< maxPolls {
            let state: QuickConnectResult
            do {
                state = try await quickConnectCall { try await client.send(Paths.getQuickConnectState(secret: secret)).value }
            } catch APIError.unacceptableStatusCode(404) {
                // Jellyfin forgets a code nobody approved ten minutes after it was asked for, and
                // then answers a poll for it as for a secret it never issued.
                throw AppError.auth(.quickConnectExpired)
            }
            if state.isAuthenticated == true, let approvedSecret = state.secret {
                yield(.authenticated(secret: approvedSecret))
                return
            }
            try await clock.sleep(for: pollInterval)
        }

        // The budget is spent with nobody approving the code: that IS expiry, typed at the layer
        // that set the deadline.
        throw AppError.auth(.quickConnectExpired)
    }

    private static func quickConnectCall<Value>(_ call: () async throws -> Value) async throws -> Value {
        do {
            return try await call()
        } catch APIError.unacceptableStatusCode(401) {
            throw AppError.auth(.quickConnectDisabled)
        }
    }
}
