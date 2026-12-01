import Foundation

/// The app's unified error type. Every subsystem maps its failures into one of these cases
/// so the UI can render a consistent `userMessage` and logs a `diagnosticDescription`
/// without leaking provider-specific detail.
public enum AppError: Error, Sendable {
    /// A transport-level URL loading failure (no connection, timeout, host unreachable).
    case network(URLError)
    /// Authentication failed — see `AuthFailure` for the specific reason.
    case auth(AuthFailure)
    /// The server returned a non-success status; `message` is its text, if any.
    case server(statusCode: Int, message: String?)
    /// The server runs a Jellyfin older than Parallax supports; `version` is what it reported.
    case serverTooOld(version: String?)
    /// The media source couldn't be resolved or prepared — see `SourceFailure`.
    case source(SourceFailure)
    /// Playback itself failed — see `PlaybackFailure`.
    case playback(PlaybackFailure)
    /// An unmapped failure; `underlying` preserves the original error for diagnostics.
    case unexpected(String, underlying: AnySendableError?)

    public var userMessage: String {
        switch self {
        case .network(let urlError):
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "Couldn't reach your server. Check your connection."
            case .timedOut:
                return "Your server took too long to respond. Try again."
            case .cannotFindHost, .cannotConnectToHost:
                return "Couldn't find your server. Check the URL, or make sure it's online."
            default:
                return "The connection failed. Try again."
            }
        case .auth(let failure):
            return failure.userMessage
        case .server:
            return "Your server returned an error. Try again in a moment."
        case .serverTooOld(let version):
            return "Parallax needs Jellyfin 12 or newer. "
                + (version.map { "This server runs \($0)." } ?? "This server didn't report its version.")
        case .source(let failure):
            return failure.userMessage
        case .playback(let failure):
            return failure.userMessage
        case .unexpected:
            return "Something went wrong. Try again."
        }
    }

    /// False when the same attempt is certain to fail the same way, so offering a retry
    /// would mislead. An unsupported format is decided from the file itself.
    public var retryCanSucceed: Bool {
        if case .playback(.unsupportedFormat) = self { false } else { true }
    }

    public var diagnosticDescription: String {
        switch self {
        case .network(let urlError):
            return "network: \(urlError.code.rawValue) \(urlError.localizedDescription)"
        case .auth(let failure):
            return "auth: \(failure)"
        case .server(let statusCode, let message):
            return "server: HTTP \(statusCode) \(message ?? "")"
        case .serverTooOld(let version):
            return "serverTooOld: \(version ?? "no version")"
        case .source(let failure):
            return "source: \(failure)"
        case .playback(.unsupportedFormat(let reason)):
            return "playback: unsupportedFormat" + (reason.map { " (\($0))" } ?? "")
        case .playback(let failure):
            return "playback: \(failure)"
        case .unexpected(let note, let underlying):
            return "unexpected: \(note) underlying=\(underlying?.diagnosticDescription ?? "nil")"
        }
    }
}

public enum AuthFailure: Sendable {
    case invalidCredentials
    case quickConnectExpired
    /// The server's admin turned Quick Connect off, so no code can be asked for.
    case quickConnectDisabled
    case tokenInvalidated
    /// A credential that WAS saved can no longer be read from the Keychain (access-group
    /// change after a bundle-id rename, device migration with ThisDeviceOnly items). The
    /// server was never contacted — recovery is re-entering the credential, and callers
    /// must never degrade this into an empty-credential connection attempt.
    case credentialUnavailable

    public var userMessage: String {
        switch self {
        case .invalidCredentials:
            return "Incorrect username or password."
        case .quickConnectExpired:
            return "The pairing code expired before this device was approved."
        case .quickConnectDisabled:
            return "Quick Connect is turned off on this server. Sign in with your username and password instead."
        case .tokenInvalidated:
            return "Your session expired. Sign in again."
        case .credentialUnavailable:
            return "The saved password couldn't be read. Enter it again in this server's settings to reconnect."
        }
    }
}

public enum SourceFailure: Sendable {
    case notFound
    case permissionDenied
    case connectionLost
    /// The server sends a whole file when part of it is asked for.
    case cannotSeek
    /// The server's certificate is not one the device trusts.
    case untrustedCertificate
    /// The address is not a WebDAV server.
    case notWebDAV
    /// The server asks for a kind of sign-in the app does not speak, named by `scheme`.
    case unsupportedSignIn(scheme: String)

    public var userMessage: String {
        switch self {
        case .notFound:
            return "Couldn't find that item."
        case .permissionDenied:
            return "You don't have access to that item."
        case .connectionLost:
            return "The connection dropped. Try again."
        case .cannotSeek:
            return "This server can't send part of a file, so its videos can't play."
        case .untrustedCertificate:
            return "The server's certificate isn't trusted by this device."
        case .notWebDAV:
            return "This address isn't a WebDAV server."
        case .unsupportedSignIn(let scheme):
            return "This server asks for \(scheme) sign-in, which Parallax doesn't support."
        }
    }

    /// Whether `userMessage` says what is wrong, so a screen shows it instead of its own guess.
    public var explainsItself: Bool {
        switch self {
        case .cannotSeek, .untrustedCertificate, .notWebDAV, .unsupportedSignIn: true
        case .notFound, .permissionDenied, .connectionLost: false
        }
    }
}

public enum PlaybackFailure: Sendable {
    case decodeFailed
    /// `reason` is what refused the file. It goes in the diagnostic, not in the message.
    case unsupportedFormat(reason: String?)
    case resourceUnavailable
    case audioSessionFailed
    /// The stream never produced a first frame inside the engine's load deadline. Distinct
    /// from `decodeFailed`, which the engine's own load watchdog used to borrow: a slow
    /// server, a cold transcode or a wedged segment fetch is not a broken file, and telling
    /// the user it is sends them looking in the wrong place.
    case startupTimedOut
    /// The file is truncated or still being written, so its index cannot be trusted.
    case incompleteFile

    public var userMessage: String {
        switch self {
        case .decodeFailed:
            return "Couldn't decode this file."
        case .unsupportedFormat:
            return "This file's format isn't supported on this device."
        case .resourceUnavailable:
            return "The stream stalled and didn't recover. Check your connection."
        case .audioSessionFailed:
            return "Couldn't start audio playback. Try again."
        case .startupTimedOut:
            return "The server took too long to start this stream. Try again."
        case .incompleteFile:
            return "This file is incomplete. It may still be copying."
        }
    }
}

public struct AnySendableError: Sendable {
    public let diagnosticDescription: String

    public init(_ error: Error) {
        self.diagnosticDescription = String(describing: error)
    }
}
