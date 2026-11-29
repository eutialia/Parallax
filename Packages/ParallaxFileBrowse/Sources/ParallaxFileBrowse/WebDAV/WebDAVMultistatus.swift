import Foundation

/// A `PROPFIND` answer, read into the entries of the folder it lists.
///
/// Servers write it differently, and this reads every way seen: an href as a path or a whole URL,
/// percent-encoded in either case of hex, the listed folder among its own entries, a property the
/// server lacks left out or sent in a 404 `propstat`, and a creation date that is the Unix epoch
/// for a server that keeps none. Behind a proxy that strips a path prefix the hrefs lack it, and
/// a server that ignores `Depth: 1` sends deeper entries; only the folder's own children are kept.
enum WebDAVMultistatus {
    /// The folder's entries, without the folder itself. nil when `body` is not a multistatus.
    static func entries(in body: Data, listing folderPath: String) -> [FileEntry]? {
        let reader = Reader()
        let parser = XMLParser(data: body)
        parser.shouldProcessNamespaces = true
        parser.delegate = reader
        guard parser.parse(), reader.sawMultistatus else { return nil }
        let folder = trimmedSlashes(folderPath)
        let paths = reader.responses.map { trimmedSlashes(decodedPath(ofHref: $0.href)) }
        let listed = listedPath(among: paths, requested: folder)
        return zip(reader.responses, paths).compactMap { response, path in
            guard path != listed, parent(of: path) == listed, let name = path.split(separator: "/").last else { return nil }
            return FileEntry(
                name: String(name),
                isDirectory: response.isCollection,
                size: response.contentLength.flatMap { Int64($0) } ?? 0,
                modifiedAt: response.lastModified.flatMap(httpDate),
                createdAt: response.creationDate.flatMap(isoDate).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
            )
        }
    }

    /// The path an href names, decoded. An href may be a whole URL or an absolute path. One with
    /// a broken escape is kept as written.
    static func decodedPath(ofHref href: String) -> String {
        var path = Substring(href.trimmingCharacters(in: .whitespacesAndNewlines))
        if let scheme = path.range(of: "://") {
            let authority = path[scheme.upperBound...]
            path = authority.firstIndex(of: "/").map { authority[$0...] } ?? "/"
        }
        return String(path).removingPercentEncoding ?? String(path)
    }

    /// The path the server wrote the listed folder under: the requested path, or the longest
    /// entry the requested path ends with, for a proxy that strips a prefix.
    private static func listedPath(among paths: [String], requested: String) -> String {
        if paths.contains(requested) { return requested }
        return paths.filter { $0.isEmpty || requested.hasSuffix("/" + $0) }.max { $0.count < $1.count } ?? requested
    }

    private static func parent(of path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }

    static func trimmedSlashes(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// RFC 1123, which `getlastmodified` is written in.
    static func httpDate(_ text: String) -> Date? {
        try? Date(text.trimmingCharacters(in: .whitespacesAndNewlines), strategy: Date.HTTPFormatStyle())
    }

    /// RFC 3339, which `creationdate` is written in, with or without fractional seconds.
    static func isoDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return (try? Date(trimmed, strategy: Date.ISO8601FormatStyle()))
            ?? (try? Date(trimmed, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    private struct Response {
        var href = ""
        var isCollection = false
        var contentLength: String?
        var lastModified: String?
        var creationDate: String?

        func merging(_ found: Response) -> Response {
            Response(
                href: href,
                isCollection: isCollection || found.isCollection,
                contentLength: found.contentLength ?? contentLength,
                lastModified: found.lastModified ?? lastModified,
                creationDate: found.creationDate ?? creationDate)
        }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        private(set) var responses: [Response] = []
        private(set) var sawMultistatus = false
        private var response: Response?
        /// The properties of the `propstat` being read, kept only when its status is 200.
        private var properties: Response?
        private var status = ""
        private var text = ""

        func parser(
            _ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String] = [:]
        ) {
            text = ""
            guard namespaceURI == "DAV:" else { return }
            switch element {
            case "multistatus": sawMultistatus = true
            case "response": response = Response()
            case "propstat":
                properties = Response()
                status = ""
            case "collection": properties?.isCollection = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(
            _ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?
        ) {
            guard namespaceURI == "DAV:" else { return }
            switch element {
            case "href" where properties == nil: response?.href = text
            case "status" where properties != nil: status = text
            case "getcontentlength": properties?.contentLength = text.trimmingCharacters(in: .whitespacesAndNewlines)
            case "getlastmodified": properties?.lastModified = text
            case "creationdate": properties?.creationDate = text
            case "propstat":
                if let found = properties, status.split(separator: " ").dropFirst().first == "200" {
                    response = response?.merging(found)
                }
                properties = nil
            case "response":
                if let response { responses.append(response) }
                response = nil
            default: break
            }
            text = ""
        }
    }
}
