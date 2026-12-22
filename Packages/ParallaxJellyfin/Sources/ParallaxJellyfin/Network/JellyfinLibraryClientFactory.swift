import Foundation
import ParallaxCore

public protocol JellyfinLibraryClientFactory: Sendable {
    func make(for session: Session) async -> JellyfinLibraryClient
}

public actor DefaultJellyfinLibraryClientFactory: JellyfinLibraryClientFactory {
    private let identityProvider: DeviceIdentityProvider
    private let onTokenRejected: @Sendable (Session) -> Void
    /// The transport clients built here run on.
    private let sessionConfiguration: URLSessionConfiguration
    private let linkQuality: ServerLinkQuality?

    /// - Parameter onTokenRejected: invoked with the session whose access token the server
    ///   rejected (HTTP 401). The app hands in a sink that drops that session so the server
    ///   surfaces as signed-out rather than silently returning nothing.
    public init(
        identityProvider: DeviceIdentityProvider,
        onTokenRejected: @escaping @Sendable (Session) -> Void,
        sessionConfiguration: URLSessionConfiguration = .default,
        linkQuality: ServerLinkQuality? = nil
    ) {
        self.identityProvider = identityProvider
        self.onTokenRejected = onTokenRejected
        self.sessionConfiguration = sessionConfiguration
        self.linkQuality = linkQuality
    }

    public func make(for session: Session) async -> JellyfinLibraryClient {
        let identity = await identityProvider.current()
        return DefaultJellyfinLibraryClient(
            session: session,
            identity: identity,
            onTokenRejected: onTokenRejected,
            sessionConfiguration: sessionConfiguration,
            linkQuality: linkQuality
        )
    }
}
