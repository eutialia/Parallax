import Foundation

/// The account a WebDAV server is signed in to with. The password is never logged and never put
/// in a URL: it is given only when the server asks for it.
public struct WebDAVAccount: Sendable {
    /// The folder whose top-level folders the user picks from.
    public let address: URL
    public let username: String
    public let password: String

    public init(address: URL, username: String, password: String) {
        self.address = address
        self.username = username
        self.password = password
    }
}

/// The app's WebDAV servers. `URLSession` keeps their connections, so there is no pool.
public struct WebDAVConnections: Sendable {
    private let transport: WebDAVTransport

    /// Every request runs on a session of `configuration`.
    public init(configuration: URLSessionConfiguration) {
        transport = WebDAVTransport(configuration: configuration)
    }

    /// The folders at the account's address, which the user picks libraries from.
    public func folders(_ account: WebDAVAccount) async throws -> [String] {
        try await share(account, folder: "").list("").filter(\.isDirectory).map(\.name)
    }

    /// One picked folder at the account's address.
    public func share(_ account: WebDAVAccount, folder: String) -> any FileShare {
        WebDAVShare(transport: transport, account: account, folder: folder)
    }
}

/// A picked folder on a WebDAV server. A listing is one `PROPFIND`, and a file is read with `GET`
/// and a `Range` header.
struct WebDAVShare: FileShare {
    let transport: WebDAVTransport
    let account: WebDAVAccount
    let folder: String

    var name: String { folder }

    /// A WebDAV server is not measured: its thumbnails start one at a time and widen as reads
    /// succeed.
    var linkClass: LinkClass? { get async { nil } }

    func measureLinkClass() async -> LinkClass? { nil }

    func list(_ path: String) async throws -> [FileEntry] {
        let url = WebDAVPath.url(address: account.address, folder: folder, path: path, isFolder: true)
        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.propfindBody.utf8)
        let (response, body) = try await transport.send(request, as: account) { response in
            (200..<300).contains(response.statusCode) ? nil : WebDAVTransport.failure(response)
        }
        // After a redirect the entries are written under the address the folder moved to.
        let listed = (response.url ?? url).path(percentEncoded: false)
        guard let entries = WebDAVMultistatus.entries(in: body, listing: listed) else {
            throw FileShareError.notWebDAV
        }
        return entries
    }

    func open(_ path: String) -> any RemoteFile {
        WebDAVFile(
            transport: transport, account: account,
            url: WebDAVPath.url(address: account.address, folder: folder, path: path, isFolder: false))
    }

    private static let propfindBody = """
        <?xml version="1.0" encoding="utf-8"?><D:propfind xmlns:D="DAV:"><D:prop><D:resourcetype/>\
        <D:getcontentlength/><D:getlastmodified/><D:creationdate/></D:prop></D:propfind>
        """
}

/// Where a share's files are on the server.
enum WebDAVPath {
    /// Only the unreserved characters of RFC 3986 go unescaped, so a name's `#`, `?`, `%`, `;`
    /// and non-Latin letters all reach the server as the name.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func url(address: URL, folder: String, path: String, isFolder: Bool) -> URL {
        let components = ([folder] + path.split(separator: "/").map(String.init)).filter { !$0.isEmpty }
        var base = address.absoluteString
        if !base.hasSuffix("/") { base += "/" }
        let tail = components.map { $0.addingPercentEncoding(withAllowedCharacters: unreserved) ?? $0 }
            .joined(separator: "/")
        let slash = isFolder && !tail.isEmpty ? "/" : ""
        guard let url = URL(string: base + tail + slash) else {
            preconditionFailure("every character of the tail is escaped, so the URL always parses")
        }
        return url
    }
}
