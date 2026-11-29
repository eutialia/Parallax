import Foundation

/// One file on a WebDAV server. Its size is asked once, and each read is a `GET` of the range, so
/// reads started together are on the wire together.
actor WebDAVFile: RemoteFile {
    private let transport: WebDAVTransport
    private let account: WebDAVAccount
    private let url: URL
    private var cachedFileSize: UInt64?
    private var transportFaulted = false
    private var isClosed = false
    private var inFlight: [UUID: Task<(HTTPURLResponse, Data), any Error>] = [:]

    init(transport: WebDAVTransport, account: WebDAVAccount, url: URL) {
        self.transport = transport
        self.account = account
        self.url = url
    }

    var hadTransportFault: Bool { transportFaulted }

    /// From a `HEAD`, or for a server that answers it without a length, from the `Content-Range`
    /// of a one-byte read.
    var fileSize: UInt64 {
        get async throws {
            if let cachedFileSize { return cachedFileSize }
            let size: UInt64 = if let length = try await headLength() { length } else { try await rangedLength() }
            cachedFileSize = size
            return size
        }
    }

    private func headLength() async throws -> UInt64? {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (response, _) = try await send(request) { response in
            (200..<300).contains(response.statusCode) ? nil : WebDAVTransport.failure(response)
        }
        return response.expectedContentLength >= 0 ? UInt64(response.expectedContentLength) : nil
    }

    private func rangedLength() async throws -> UInt64 {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (response, _) = try await send(request) { response in
            switch response.statusCode {
            case 206, 416: Self.contentRange(of: response)?.total == nil ? .cannotSeek : nil
            case 200: .cannotSeek
            default: WebDAVTransport.failure(response)
            }
        }
        guard let total = Self.contentRange(of: response)?.total else { throw FileShareError.cannotSeek }
        return total
    }

    /// Up to `length` bytes at `offset`. A read that crosses the end returns what is left, and one
    /// past the end returns nothing. A server that answers with the whole file, with another range,
    /// or with "past the end" short of a size it gave, fails the read as `cannotSeek` before the
    /// body downloads, unless the whole file is what was asked for.
    func read(offset: UInt64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        let (last, overflow) = offset.addingReportingOverflow(UInt64(length) - 1)
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-\(overflow ? UInt64.max : last)", forHTTPHeaderField: "Range")
        // A compressed answer has no length and no ranges, and would read as a server that cannot seek.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let knownSize = cachedFileSize
        let (response, body) = try await send(request) { response in
            let range = Self.contentRange(of: response)
            switch response.statusCode {
            case 206 where range == nil || range?.first == offset: return nil
            case 416 where offset >= (range?.total ?? knownSize ?? 0): return nil
            case 200 where offset == 0 && (0...Int64(length)).contains(response.expectedContentLength): return nil
            case 200, 206, 416: return .cannotSeek
            default: return WebDAVTransport.failure(response)
            }
        }
        return response.statusCode == 416 ? Data() : body.prefix(length)
    }

    /// The first byte and the file's size in a `Content-Range` such as `bytes 0-499/1234`, or
    /// `bytes */1234` on a 416. Either is nil when the server writes it as `*` or leaves it out.
    static func contentRange(of response: HTTPURLResponse) -> (first: UInt64?, total: UInt64?)? {
        guard let header = response.value(forHTTPHeaderField: "Content-Range"),
              let match = header.wholeMatch(of: /\s*bytes\s+(\*|(\d+)-\d+)\/(\*|\d+)\s*/.ignoresCase())
        else { return nil }
        return (match.output.2.flatMap { UInt64($0) }, UInt64(match.output.3))
    }

    func markUnreusable() {}

    func close() {
        isClosed = true
        for task in inFlight.values { task.cancel() }
        inFlight = [:]
    }

    /// One request, cancelled when the file is closed.
    private func send(
        _ request: URLRequest, screen: @escaping WebDAVTransport.Screen
    ) async throws -> (HTTPURLResponse, Data) {
        guard !isClosed else { throw CancellationError() }
        let id = UUID()
        let (transport, account) = (transport, account)
        let task = Task { try await transport.send(request, as: account, screen: screen) }
        inFlight[id] = task
        defer { inFlight[id] = nil }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            if let failure = error as? FileShareError, failure.isTransport { transportFaulted = true }
            throw error
        }
    }
}
