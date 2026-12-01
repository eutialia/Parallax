/// What the Home tab shows: its feed's placeholder, the feed, a failure, or the note that only a
/// Jellyfin server feeds Home.
public nonisolated enum HomeScreen: Hashable, Sendable {
    case loading
    case loaded
    case failed(message: String)
    /// No Jellyfin server is configured, so there is no feed; file-server libraries live in Library.
    case unavailable

    public static let failureTitle = "Couldn't load Home"
    public static let unavailableTitle = "No Home Feed"
    public static let unavailableMessage = "Home highlights like Continue Watching and Next Up come from a Jellyfin server. Browse your other libraries from the Library section."
}

extension AppModel {
    public var homeScreen: HomeScreen {
        guard let home else {
            return router.destination == .home && router.activeServerID == nil ? .unavailable : .loading
        }
        return switch home.state {
        case .idle, .loading: .loading
        case .loaded: .loaded
        case .failed(let message): .failed(message: message)
        }
    }
}
