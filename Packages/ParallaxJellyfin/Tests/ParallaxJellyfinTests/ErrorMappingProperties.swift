import Foundation
import Get
import JellyfinAPI
import ParallaxCore
import ParallaxCoreTestSupport
import Testing
import ParallaxJellyfin

@Suite("What a Jellyfin failure reads as")
struct ErrorMappingProperties {
    /// A failure as one of the shapes the mapping tells apart, with what it must read as.
    enum Expected {
        case same(AppError)
        case network(URLError.Code)
        case auth(AuthFailure)
        case server(Int)
        case unexpected(typeName: String)
    }

    struct NamedLikeAnAuthFailure: Error, CustomStringConvertible { let description: String }
    enum QuickConnectError: Error { case maxPollingHit }

    private static let urlCodes: [URLError.Code] = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
        .badServerResponse, .cancelled, .secureConnectionFailed, .userAuthenticationRequired, .unknown,
    ]

    /// HTTP statuses around 401 and across every class a server answers with.
    private static func status(_ random: inout SeededGenerator) -> Int {
        Gen.pick([100, 200, 204, 301, 399, 400, 401, 402, 403, 404, 429, 500, 503, 599], &random)
            + Int.random(in: 0...1, using: &random) * Int.random(in: 0...99, using: &random)
    }

    private static func appError(_ random: inout SeededGenerator) -> AppError {
        switch Int.random(in: 0..<5, using: &random) {
        case 0: .auth(Gen.pick([.invalidCredentials, .quickConnectExpired, .quickConnectDisabled, .tokenInvalidated, .credentialUnavailable], &random))
        case 1: .server(statusCode: status(&random), message: Gen.maybe("busy", &random))
        case 2: .network(URLError(Gen.pick(urlCodes, &random)))
        case 3: .serverTooOld(version: Gen.maybe("10.8.13", &random))
        default: .unexpected("note \(Int.random(in: 0...99, using: &random))", underlying: nil)
        }
    }

    /// Unknown failures whose names and descriptions read like the ones the mapping classifies.
    private static func unknown(_ random: inout SeededGenerator) -> any Error {
        switch Int.random(in: 0..<5, using: &random) {
        case 0: NamedLikeAnAuthFailure(description: Gen.pick(["maxPollingHit", "401", "noAccessToken", "URLError"], &random))
        case 1: QuickConnectError.maxPollingHit
        case 2: NSError(domain: Gen.pick([NSCocoaErrorDomain, "JellyfinAPI", "NSURLErrorDomainX"], &random), code: status(&random))
        case 3: DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unacceptableStatusCode(401)"))
        default: CancellationError()
        }
    }

    private static func sample(_ random: inout SeededGenerator) -> (error: any Error, expected: Expected) {
        switch Int.random(in: 0..<6, using: &random) {
        case 0:
            let error = appError(&random)
            return (error, .same(error))
        case 1:
            let code = Gen.pick(urlCodes, &random)
            return Bool.random(using: &random)
                ? (URLError(code), .network(code))
                : (NSError(domain: NSURLErrorDomain, code: code.rawValue), .network(code))
        case 2:
            return (JellyfinClient.ClientError.noAccessToken, .auth(.invalidCredentials))
        case 3, 4:
            let code = Self.status(&random)
            return (APIError.unacceptableStatusCode(code), code == 401 ? .auth(.invalidCredentials) : .server(code))
        default:
            let error = unknown(&random)
            return (error, .unexpected(typeName: String(describing: type(of: error))))
        }
    }

    /// A 401 here comes only from sign-in and Quick Connect, whose clients carry no validator, so it
    /// is a rejected credential, never an expired session. Every other failure is read by its type,
    /// never by its name or description.
    @Test("a failure reads as itself when typed, as network with its code, as a rejected credential for a missing token or a 401, as the server's status, and as unexpected with its type otherwise")
    func classification() {
        var random = SeededGenerator(seed: 0xE440)
        for _ in 0..<1_000 {
            let (error, expected) = Self.sample(&random)
            let mapped = ErrorMapping.appError(from: error)
            switch (expected, mapped) {
            case let (.same(original), _):
                #expect(mapped.diagnosticDescription == original.diagnosticDescription)
            case let (.network(code), .network(urlError)):
                #expect(urlError.code == code)
            case let (.auth(failure), .auth(mappedFailure)):
                #expect(mappedFailure == failure)
            case let (.server(status), .server(code, message)):
                #expect(code == status && message == nil)
            case let (.unexpected(typeName), .unexpected(note, underlying)):
                #expect(note.contains(typeName))
                #expect(underlying?.diagnosticDescription == String(describing: error))
            default:
                Issue.record("\(error) read as \(mapped.diagnosticDescription), expected \(expected)")
            }
        }
    }
}
