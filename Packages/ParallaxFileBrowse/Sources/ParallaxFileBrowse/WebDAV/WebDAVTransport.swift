import Foundation
import os

/// The HTTP requests of every WebDAV share, on one `URLSession`. The session keeps the
/// connections and follows redirects; this signs each request in and lets it refuse a response
/// before its body arrives.
///
/// Each request carries its account's Basic credentials rather than waiting for a challenge: a
/// challenge costs every ranged read a second round trip, and a credential the session stores
/// for a host would be sent for every account on it. For the same reason the session keeps no
/// cookies: a server's session cookie would sign in a later request with another password. A
/// server that asks for anything but Basic is refused as `unsupportedSignIn`. An account with
/// neither a username nor a password signs nothing, since a server open to anyone may still
/// refuse an empty Basic pair.
final class WebDAVTransport: Sendable {
    /// What a request makes of a response's status line and headers: nil to take the body, or
    /// the failure to end the request with before the body is downloaded.
    typealias Screen = @Sendable (HTTPURLResponse) -> FileShareError?

    /// Lazily constructed on first `send(...)` so app launch pays zero `URLSession`/dylib
    /// startup cost when no WebDAV request is made (measured 20 ms on Main Thread on Apple TV 4K).
    private let configuration: URLSessionConfiguration
    private let sessionLock = OSAllocatedUnfairLock<URLSession?>(initialState: nil)
    private let delegate = Delegate()

    init(configuration: URLSessionConfiguration) {
        self.configuration = configuration.copy() as! URLSessionConfiguration
    }

    private func activeSession() -> URLSession {
        sessionLock.withLock { existing in
            if let existing { return existing }
            let config = configuration.copy() as! URLSessionConfiguration
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let created = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            existing = created
            return created
        }
    }

    /// The session holds its delegate until it is invalidated.
    deinit {
        sessionLock.withLock { $0 }?.finishTasksAndInvalidate()
    }

    /// The response and its body. A status `screen` refuses throws its failure, a transport
    /// failure throws its `FileShareError`, and a cancelled caller cancels the request.
    func send(
        _ request: URLRequest, as account: WebDAVAccount, screen: @escaping Screen
    ) async throws -> (HTTPURLResponse, Data) {
        var signed = request
        if !account.username.isEmpty || !account.password.isEmpty {
            let pair = Data("\(account.username):\(account.password)".utf8).base64EncodedString()
            signed.setValue("Basic \(pair)", forHTTPHeaderField: "Authorization")
        }
        let task = activeSession().dataTask(with: signed)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.begin(task, screen: screen, continuation: continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// What a failed load stands for.
    static func failure(_ error: any Error) -> any Error {
        guard let error = error as? URLError else { return FileShareError.connectionLost }
        switch error.code {
        case .cancelled:
            return CancellationError()
        case .timedOut:
            return FileShareError.timedOut
        case .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return FileShareError.untrustedCertificate
        case .userAuthenticationRequired, .userCancelledAuthentication:
            return FileShareError.signInRefused
        default:
            return FileShareError.connectionLost
        }
    }

    /// What a response other than the one a request wanted stands for.
    static func failure(_ response: HTTPURLResponse) -> FileShareError {
        switch response.statusCode {
        case 401:
            let offered = response.value(forHTTPHeaderField: "WWW-Authenticate") ?? ""
            guard !offered.localizedCaseInsensitiveContains("basic"),
                  let scheme = offered.prefixMatch(of: /\s*([A-Za-z0-9!#$%&'*+.^_`|~-]{1,32})/)?.output.1
            else { return .signInRefused }
            return .unsupportedSignIn(scheme: String(scheme))
        case 403: return .permissionDenied
        case 404, 410: return .notFound
        case 405, 501: return .notWebDAV
        default: return .refused(status: UInt32(clamping: response.statusCode))
        }
    }

    /// Whether a redirect from `from` to `to` may carry the account's credentials: only to the same
    /// host, over the same scheme and port or from http up to https.
    static func keepsCredentials(from: URL, to: URL) -> Bool {
        guard let host = from.host()?.lowercased(), host == to.host()?.lowercased() else { return false }
        switch (from.scheme?.lowercased(), to.scheme?.lowercased()) {
        case ("https", "https"): return (from.port ?? 443) == (to.port ?? 443)
        case ("http", "http"): return (from.port ?? 80) == (to.port ?? 80)
        case ("http", "https"): return true
        default: return false
        }
    }
}

/// The session's delegate: each request's screen, continuation and body, by task.
private final class Delegate: NSObject, URLSessionDataDelegate, Sendable {
    private struct Exchange {
        let screen: WebDAVTransport.Screen
        let continuation: CheckedContinuation<(HTTPURLResponse, Data), any Error>
        var response: HTTPURLResponse?
        var body = Data()
        var refusal: FileShareError?
    }

    private let exchanges = OSAllocatedUnfairLock(initialState: [Int: Exchange]())

    func begin(
        _ task: URLSessionTask, screen: @escaping WebDAVTransport.Screen,
        continuation: CheckedContinuation<(HTTPURLResponse, Data), any Error>
    ) {
        exchanges.withLock { $0[task.taskIdentifier] = Exchange(screen: screen, continuation: continuation) }
    }

    /// URLSession drops the Authorization header on every redirect. It goes back on only where
    /// `keepsCredentials` allows, so a server that moves a folder or forces https still signs in,
    /// and another host never sees the password.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        var next = request
        let original = task.originalRequest
        if let from = original?.url, let to = request.url, WebDAVTransport.keepsCredentials(from: from, to: to) {
            next.setValue(original?.value(forHTTPHeaderField: "Authorization"), forHTTPHeaderField: "Authorization")
        } else {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let response = response as? HTTPURLResponse else {
            exchanges.withLock { $0[dataTask.taskIdentifier]?.refusal = .notWebDAV }
            completionHandler(.cancel)
            return
        }
        let refusal: FileShareError? = exchanges.withLock { exchanges in
            guard var exchange = exchanges[dataTask.taskIdentifier] else { return nil }
            exchange.response = response
            exchange.refusal = exchange.screen(response)
            exchanges[dataTask.taskIdentifier] = exchange
            return exchange.refusal
        }
        completionHandler(refusal == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        exchanges.withLock { $0[dataTask.taskIdentifier]?.body.append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let exchange = exchanges.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let refusal = exchange.refusal {
            exchange.continuation.resume(throwing: refusal)
        } else if let error {
            exchange.continuation.resume(throwing: WebDAVTransport.failure(error))
        } else if let response = exchange.response {
            exchange.continuation.resume(returning: (response, exchange.body))
        } else {
            exchange.continuation.resume(throwing: FileShareError.connectionLost)
        }
    }
}
