import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

@Suite("What a failure tells the user, and what it keeps for the log")
struct AppErrorProperties {
    /// One name per failure the app can show. `Case(of:)` and `make(_:_:)` switch with no default,
    /// so a new `AppError`, `AuthFailure`, `SourceFailure` or `PlaybackFailure` case does not compile
    /// until it is listed here, and once listed every property below runs over it.
    enum Case: CaseIterable {
        /// Transport failures by what the user does next: check their connection, wait and try
        /// again, check the address, or just try again.
        case offline, timedOut, hostNotFound, otherTransport
        case invalidCredentials, quickConnectExpired, quickConnectDisabled, tokenInvalidated, credentialUnavailable
        case server
        case serverTooOld
        case notFound, permissionDenied, connectionLost, cannotSeek, untrustedCertificate, notWebDAV, unsupportedSignIn
        case decodeFailed, unsupportedFormat, resourceUnavailable, audioSessionFailed, startupTimedOut, incompleteFile
        case unexpected

        init(of error: AppError) {
            switch error {
            case .network(let urlError): self = AppErrorProperties.transport.first { $0.value.contains(urlError.code) }?.key ?? .otherTransport
            case .auth(.invalidCredentials): self = .invalidCredentials
            case .auth(.quickConnectExpired): self = .quickConnectExpired
            case .auth(.quickConnectDisabled): self = .quickConnectDisabled
            case .auth(.tokenInvalidated): self = .tokenInvalidated
            case .auth(.credentialUnavailable): self = .credentialUnavailable
            case .server: self = .server
            case .serverTooOld: self = .serverTooOld
            case .source(.notFound): self = .notFound
            case .source(.permissionDenied): self = .permissionDenied
            case .source(.connectionLost): self = .connectionLost
            case .source(.cannotSeek): self = .cannotSeek
            case .source(.untrustedCertificate): self = .untrustedCertificate
            case .source(.notWebDAV): self = .notWebDAV
            case .source(.unsupportedSignIn): self = .unsupportedSignIn
            case .playback(.decodeFailed): self = .decodeFailed
            case .playback(.unsupportedFormat): self = .unsupportedFormat
            case .playback(.resourceUnavailable): self = .resourceUnavailable
            case .playback(.audioSessionFailed): self = .audioSessionFailed
            case .playback(.startupTimedOut): self = .startupTimedOut
            case .playback(.incompleteFile): self = .incompleteFile
            case .unexpected: self = .unexpected
            }
        }
    }

    /// A generated failure, with the payload text that belongs in the log and never in the message.
    struct Sample {
        let error: AppError
        /// Detail the diagnostic must carry and the message must not.
        let detail: [String]
        /// Text the user needs to read, which the message carries and which may hold digits: the
        /// version a server reports, the name of a sign-in scheme.
        let readable: [String]
    }

    /// Transport codes by the failure each one is to the user.
    private static let transport: [Case: [URLError.Code]] = [
        .offline: [.notConnectedToInternet, .networkConnectionLost],
        .timedOut: [.timedOut],
        .hostNotFound: [.cannotFindHost, .cannotConnectToHost],
        .otherTransport: [
            .badServerResponse, .cancelled, .secureConnectionFailed, .dataNotAllowed, .dnsLookupFailed,
            .serverCertificateUntrusted, .badURL, .resourceUnavailable, .userAuthenticationRequired,
        ],
    ]
    /// What servers report: release versions, a pre-release, and none at all.
    private static let versions: [String?] = ["10.8.13", "11.0.3", "10.10.0-rc2", "4.1", nil]
    /// `WWW-Authenticate` schemes a WebDAV server answers with, one with digits in its name.
    private static let schemes = ["NTLM", "Negotiate", "Digest", "Bearer", "SCRAM-SHA-256"]

    /// A token no message contains by accident: digits, punctuation, and letters no message uses.
    private static func token(_ random: inout SeededGenerator) -> String {
        "zq\(Int.random(in: 100...99_999, using: &random))x"
    }

    static func make(_ kind: Case, _ random: inout SeededGenerator) -> Sample {
        switch kind {
        case .offline, .timedOut, .hostNotFound, .otherTransport:
            let code = transport[kind]!.randomElement(using: &random)!
            return Sample(error: .network(URLError(code)), detail: [String(code.rawValue)], readable: [])
        case .invalidCredentials: return Sample(error: .auth(.invalidCredentials), detail: [], readable: [])
        case .quickConnectExpired: return Sample(error: .auth(.quickConnectExpired), detail: [], readable: [])
        case .quickConnectDisabled: return Sample(error: .auth(.quickConnectDisabled), detail: [], readable: [])
        case .tokenInvalidated: return Sample(error: .auth(.tokenInvalidated), detail: [], readable: [])
        case .credentialUnavailable: return Sample(error: .auth(.credentialUnavailable), detail: [], readable: [])
        case .server:
            let status = Int.random(in: 300...599, using: &random)
            let text = Bool.random(using: &random) ? token(&random) : nil
            return Sample(
                error: .server(statusCode: status, message: text),
                detail: [String(status)] + (text.map { [$0] } ?? []), readable: [])
        case .serverTooOld:
            let version = versions.randomElement(using: &random)!
            return Sample(error: .serverTooOld(version: version), detail: [], readable: version.map { [$0] } ?? [])
        case .notFound: return Sample(error: .source(.notFound), detail: [], readable: [])
        case .permissionDenied: return Sample(error: .source(.permissionDenied), detail: [], readable: [])
        case .connectionLost: return Sample(error: .source(.connectionLost), detail: [], readable: [])
        case .cannotSeek: return Sample(error: .source(.cannotSeek), detail: [], readable: [])
        case .untrustedCertificate: return Sample(error: .source(.untrustedCertificate), detail: [], readable: [])
        case .notWebDAV: return Sample(error: .source(.notWebDAV), detail: [], readable: [])
        case .unsupportedSignIn:
            let scheme = schemes.randomElement(using: &random)!
            return Sample(error: .source(.unsupportedSignIn(scheme: scheme)), detail: [], readable: [scheme])
        case .decodeFailed: return Sample(error: .playback(.decodeFailed), detail: [], readable: [])
        case .unsupportedFormat:
            let reason = Bool.random(using: &random) ? "h264 High 10 \(token(&random))" : nil
            return Sample(error: .playback(.unsupportedFormat(reason: reason)), detail: reason.map { [$0] } ?? [], readable: [])
        case .resourceUnavailable: return Sample(error: .playback(.resourceUnavailable), detail: [], readable: [])
        case .audioSessionFailed: return Sample(error: .playback(.audioSessionFailed), detail: [], readable: [])
        case .startupTimedOut: return Sample(error: .playback(.startupTimedOut), detail: [], readable: [])
        case .incompleteFile: return Sample(error: .playback(.incompleteFile), detail: [], readable: [])
        case .unexpected:
            struct Underlying: Error { let note: String }
            let note = token(&random)
            let underlying = Bool.random(using: &random) ? token(&random) : nil
            return Sample(
                error: .unexpected(note, underlying: underlying.map { AnySendableError(Underlying(note: $0)) }),
                detail: [note] + (underlying.map { [$0] } ?? ["underlying=nil"]), readable: [])
        }
    }

    /// Every case, several times over with fresh payloads.
    private static func samples(seed: UInt64) -> [Sample] {
        var random = SeededGenerator(seed: seed)
        return (0..<12).flatMap { _ in Case.allCases.map { make($0, &random) } }
    }

    @Test("the generator makes every case it names")
    func generatorCoversEveryCase() {
        var random = SeededGenerator(seed: 1)
        for kind in Case.allCases {
            #expect(Case(of: Self.make(kind, &random).error) == kind)
        }
    }

    /// A user acts on words, not codes. The digits a message may hold are the ones the user needs to
    /// read: the version a server runs, the version Parallax needs, the name of a sign-in scheme.
    @Test("a message is never empty and holds no error code, status, type name or log detail")
    func messagesHoldNoCode() {
        for sample in Self.samples(seed: 0xA44E) {
            let message = sample.error.userMessage
            #expect(message.isEmpty == false)
            for leak in sample.detail + ["URLError", "Error Domain", "AppError", "Failure"] {
                #expect(message.contains(leak) == false, "\(sample.error.diagnosticDescription) → \(message)")
            }
            let withoutReadable = sample.readable.filter { !$0.isEmpty }
                .reduce(message) { $0.replacingOccurrences(of: $1, with: "") }
                .replacing(/Jellyfin \d+/, with: "")
            #expect(withoutReadable.allSatisfy { !$0.isNumber }, "\(sample.error.diagnosticDescription) → \(message)")
            for text in sample.readable where !text.isEmpty {
                #expect(message.contains(text), "\(sample.error.diagnosticDescription) → \(message)")
            }
        }
    }

    @Test("the diagnostic names its subsystem first and keeps every detail the message withholds")
    func diagnosticsKeepTheDetail() {
        let subsystem: [Case: String] = Dictionary(uniqueKeysWithValues: Case.allCases.map { kind in
            var random = SeededGenerator(seed: 2)
            let tag = switch Self.make(kind, &random).error {
            case .network: "network:"
            case .auth: "auth:"
            case .server: "server:"
            case .serverTooOld: "serverTooOld:"
            case .source: "source:"
            case .playback: "playback:"
            case .unexpected: "unexpected:"
            }
            return (kind, tag)
        })
        for sample in Self.samples(seed: 0xD1A6) {
            let diagnostic = sample.error.diagnosticDescription
            #expect(diagnostic.hasPrefix(subsystem[Case(of: sample.error)]!), "\(diagnostic)")
            for detail in sample.detail + sample.readable {
                #expect(diagnostic.contains(detail), "\(diagnostic) lacks \(detail)")
            }
        }
    }

    /// A shared message would let one failure pass for another: an audio-session failure once read
    /// as a connectivity problem, which sent people to their router instead of Settings.
    @Test("two failures share a message only when they are the same failure")
    func messagesAreDistinctPerFailure() {
        var byMessage: [String: Set<Case>] = [:]
        for sample in Self.samples(seed: 0xD157) {
            byMessage[sample.error.userMessage, default: []].insert(Case(of: sample.error))
        }
        for (message, kinds) in byMessage {
            #expect(kinds.count == 1, "\(kinds) all read \"\(message)\"")
        }
    }

    /// The screens that ask (adding a file server, the root of a share) show a failure's own
    /// message when it says what is wrong with the server. A missing item, a refused item or a
    /// dropped connection is theirs to explain.
    @Test("a source failure explains itself exactly when its message is about the server")
    func sourceFailureExplainsItselfWhenItNamesTheServer() {
        for sample in Self.samples(seed: 0x5E1F) {
            guard case .source(let failure) = sample.error else { continue }
            #expect(failure.explainsItself == failure.userMessage.contains("server"), "\(failure) → \(failure.userMessage)")
        }
    }

    @Test("a retry is offered for every failure but a file whose format is unsupported")
    func retryIsRuledOutOnlyForUnsupportedFormat() {
        for sample in Self.samples(seed: 0x4E7) {
            #expect(sample.error.retryCanSucceed == (Case(of: sample.error) != .unsupportedFormat))
        }
    }
}
