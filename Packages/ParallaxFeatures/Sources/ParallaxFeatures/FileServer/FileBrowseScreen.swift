import Foundation

/// What one browse level shows.
public nonisolated enum FileBrowseScreen: Equatable, Sendable {
    /// The wall's placeholder, while the level opens or first lists.
    case loading
    /// The listed folders and videos.
    case wall
    /// The level couldn't be opened: the saved password couldn't be read, or the Keychain failed.
    case cantOpen(FileBrowseNotice)
    /// The server refused the saved sign-in, at any depth.
    case signInRefused(FileBrowseNotice)
    /// The share root wouldn't list, for a reason its message doesn't explain.
    case shareUnavailable(FileBrowseNotice)
    /// The folder wouldn't list.
    case folderFailed(FileBrowseNotice)
    /// The folder holds no subfolders or playable media.
    case empty(FileBrowseNotice)
}

/// The words a browse level shows in place of its wall.
public nonisolated struct FileBrowseNotice: Equatable, Sendable {
    public let title: String
    public let message: String
    /// The label of the button that re-enters the server's password, when the notice offers it.
    public let passwordRecovery: String?

    public init(title: String, message: String, passwordRecovery: String? = nil) {
        self.title = title
        self.message = message
        self.passwordRecovery = passwordRecovery
    }
}

extension FileBrowseViewModel {
    /// The level's inline title: its folder's name, or the share's at the root.
    public var title: String {
        path.path.split(separator: "/").last.map(String.init) ?? path.share
    }

    public var screen: FileBrowseScreen {
        let server = path.ref.data
        let cantOpenTitle = "Can’t Open \(server.shareNoun.capitalized)"
        switch setup {
        case .opening:
            return .loading
        case .failed(let message):
            return .cantOpen(FileBrowseNotice(title: cantOpenTitle, message: message))
        case .credentialLost:
            return .cantOpen(FileBrowseNotice(
                title: cantOpenTitle,
                message: "The saved password couldn’t be read. Enter it again to reconnect.",
                passwordRecovery: Self.enterPassword
            ))
        case .open:
            break
        }
        guard folders.isEmpty, media.isEmpty else { return .wall }
        switch listing {
        case .loading:
            return .loading
        // A password can go stale on the server while the user is folders deep, so the repair is
        // offered at any depth rather than only at the share root.
        case .failed(let failure) where failure.isSignInRefusal:
            return .signInRefused(FileBrowseNotice(
                title: "Sign-In Refused",
                message: "\(server.host) rejected the sign-in. Enter the password again to reconnect.",
                passwordRecovery: Self.enterPassword
            ))
        case .failed(let failure) where path.path.isEmpty && !failure.explainsItself:
            return .shareUnavailable(FileBrowseNotice(
                title: "\(server.shareNoun.capitalized) Unavailable",
                message: "The \(path.share) \(server.shareNoun) isn’t available on \(server.host). It may be offline, renamed, or no longer shared. If it’s gone for good, remove it from this server in Settings."
            ))
        case .failed(let failure):
            return .folderFailed(FileBrowseNotice(title: "Couldn’t Open \(title)", message: failure.message))
        case .idle, .revalidating, .listed:
            return .empty(FileBrowseNotice(title: "Nothing Here", message: "This folder has no subfolders or playable media."))
        }
    }

    private static let enterPassword = "Enter Password…"
}
