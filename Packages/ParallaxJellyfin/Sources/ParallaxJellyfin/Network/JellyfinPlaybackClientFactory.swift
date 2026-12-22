import Foundation
import ParallaxCore

public protocol JellyfinPlaybackClientFactory: Sendable {
    func make(for session: Session) async -> JellyfinPlaybackClient
}

public actor DefaultJellyfinPlaybackClientFactory: JellyfinPlaybackClientFactory {
    private let identityProvider: DeviceIdentityProvider
    private let onTokenRejected: @Sendable (Session) -> Void
    /// The transport clients built here run on.
    private let sessionConfiguration: URLSessionConfiguration
    private let linkQuality: ServerLinkQuality?

    /// - Parameter onTokenRejected: see `DefaultJellyfinLibraryClientFactory`. Playback shares
    ///   the same sink so one revoked token is reported once, wherever it's noticed first.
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

    public func make(for session: Session) async -> JellyfinPlaybackClient {
        let identity = await identityProvider.current()
        return DefaultJellyfinPlaybackClient(
            session: session,
            identity: identity,
            onTokenRejected: onTokenRejected,
            sessionConfiguration: sessionConfiguration,
            linkQuality: linkQuality
        )
    }
}
