import Foundation
import ParallaxJellyfin

nonisolated extension Session {
    /// The host shown in server rows and pages, with one fallback for the whole app so a server
    /// never reads differently in two places when `URL.host()` is nil.
    public var displayHost: String {
        serverURL.host() ?? serverName
    }
}
