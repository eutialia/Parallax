import Foundation
import ParallaxCore

/// One root the app browses and plays from: an SMB share, or a folder picked on a WebDAV server.
/// Paths are relative to it, with `/` between components; the root is `""`.
///
/// Every failure it throws is a `FileShareError`, or `CancellationError` when the caller left.
public protocol FileShare: Sendable {
    /// What item ids name it by: the share's name, or the picked folder's.
    var name: String { get }
    /// One folder level, in the server's order.
    func list(_ path: String) async throws -> [FileEntry]
    /// A file, opened on its first read.
    func open(_ path: String) -> any RemoteFile
    /// How the server's link has measured so far, nil while nothing has.
    var linkClass: LinkClass? { get async }
    /// `linkClass`, measuring it once when nothing has. nil when it cannot be measured.
    func measureLinkClass() async -> LinkClass?
}

/// One file on a share, read at any offset: for the container probe, a sidecar, and the local
/// server that feeds AVPlayer.
public protocol RemoteFile: RandomAccessReading {
    /// Whether any request failed because the link did, not the file. A caller uses it to not
    /// blame the file.
    var hadTransportFault: Bool { get async }
    /// Ends the file. Reads still waiting fail as cancelled at once.
    func close() async
    /// Makes `close` drop the connection instead of keeping it for the next file. For a
    /// connection held so long, by a playback of hours, that it may have degraded without a read
    /// ever failing.
    func markUnreusable() async
}

/// One entry of a folder listing.
public struct FileEntry: Sendable, Hashable, Identifiable {
    public let name: String
    /// A folder has one entry of a name.
    public var id: String { name }
    public let isDirectory: Bool
    public let size: Int64
    /// When the contents were last written. nil when the server omits it.
    public let modifiedAt: Date?
    /// When the file was created. nil when the server omits it, which many do, so the date sort
    /// puts a missing value last.
    public let createdAt: Date?

    public init(name: String, isDirectory: Bool, size: Int64, modifiedAt: Date?, createdAt: Date? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.createdAt = createdAt
    }
}

/// Whether a server is on the same network or across a tunnel. It steers how hard thumbnails are
/// fetched. It says nothing about throughput.
public enum LinkClass: Sendable, Equatable {
    case lan
    case wan
}

/// A share or folder a server offers an account, before the user picks it: an SMB share with the
/// server's comment on it, or a WebDAV folder, which has none.
public struct OfferedShare: Sendable, Hashable {
    public let name: String
    public let comment: String
    public init(name: String, comment: String) {
        self.name = name
        self.comment = comment
    }
}
