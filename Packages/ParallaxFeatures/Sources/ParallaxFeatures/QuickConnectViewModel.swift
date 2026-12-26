import Foundation
import Observation
import ParallaxCore
import ParallaxJellyfin

@Observable
@MainActor
public final class QuickConnectViewModel {
    public enum UIState: Equatable {
        case idle
        case starting
        case awaitingCode
        case showingCode(String)
        case signingIn
        case failure(String)
    }

    public private(set) var uiState: UIState = .idle

    /// What the screen says in each state: the wait, how to enter the code, or why it failed.
    public var statusText: String {
        switch uiState {
        case .idle, .starting, .awaitingCode: "Getting a code from your server…"
        case .showingCode: "Open Jellyfin on the web, go to your user menu → Quick Connect, and enter this code:"
        case .signingIn: "Signing you in…"
        case .failure(let message): message
        }
    }

    /// The note under a code while it waits for someone to approve it.
    public var approvalNote: String? {
        if case .showingCode = uiState { "Waiting for approval…" } else { nil }
    }

    /// Whether the screen offers to start over with a new code: after a failure.
    public var offersRetry: Bool {
        if case .failure = uiState { true } else { false }
    }

    private let sessionManager: SessionManager
    /// Runs once the server has approved this device and the session is saved: the same success
    /// path a password sign-in takes.
    private let onSignedIn: (Session) async -> Void

    init(sessionManager: SessionManager, onSignedIn: @escaping (Session) async -> Void) {
        self.sessionManager = sessionManager
        self.onSignedIn = onSignedIn
    }

    /// Drives the Quick Connect stream to completion. Designed to be invoked
    /// from a SwiftUI `.task(id:)` so the Task's cancellation lifetime is tied
    /// to the view's identity — no manual cancel(), no strong-self retention.
    public func consume(serverURLInput: String) async {
        guard let url = LoginViewModel.normalize(serverURLInput) else {
            uiState = .failure("That server URL doesn’t look right. Switch back to password sign-in to fix it.")
            return
        }
        uiState = .starting
        for await status in await sessionManager.signInWithQuickConnect(server: url) {
            apply(status)
            if case .signedIn(let session) = status { await onSignedIn(session) }
        }
    }

    private func apply(_ status: QuickConnectStatus) {
        switch status {
        case .waitingForCode:
            uiState = .awaitingCode
        case .polling(let code):
            uiState = .showingCode(code)
        case .signedIn:
            uiState = .signingIn
        case .expired:
            uiState = .failure("The pairing code expired before this device was approved.")
        case .failed(let reason):
            uiState = .failure(reason)
        }
    }
}
