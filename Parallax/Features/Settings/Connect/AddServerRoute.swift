import SwiftUI
import ParallaxFeatures

/// The sign-in form each kind of server opens. Three stacks push these: Settings, the iPhone's
/// Add Server sheet, and the signed-out Connect screen.
enum AddServerRoute: Hashable {
    case jellyfin
    /// Signing in again to a server Parallax still has; the payload is its address, to pre-fill.
    case signInAgain(String)
    case smb
    case webDAV

    fileprivate var title: String {
        switch self {
        case .jellyfin: "Jellyfin"
        case .signInAgain: "Sign In Again"
        case .smb: "Network Share"
        case .webDAV: "WebDAV"
        }
    }
}

extension View {
    /// - Parameters:
    ///   - onSignedIn: Runs after a Jellyfin sign-in. Nil on the signed-out root, where the form
    ///     moves the router itself.
    ///   - onAdded: Runs after a file server is saved.
    func addServerDestinations(
        app: AppModel, onSignedIn: (() -> Void)?, onAdded: @escaping () -> Void
    ) -> some View {
        navigationDestination(for: AddServerRoute.self) { route in
            Group {
                switch route {
                case .jellyfin: LoginView(app: app, onSignedIn: onSignedIn)
                case .signInAgain(let address): LoginView(app: app, prefilledServerURL: address, onSignedIn: onSignedIn)
                case .smb: SMBLoginView(app: app, onAdded: onAdded)
                case .webDAV: WebDAVLoginView(app: app, onAdded: onAdded)
                }
            }
            .navigationTitle(route.title)
            #if !os(tvOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .tvHidesTabSidebar()
        }
    }
}
