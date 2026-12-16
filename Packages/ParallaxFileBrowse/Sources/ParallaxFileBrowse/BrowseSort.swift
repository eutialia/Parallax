import Foundation

/// How one SMB browse level orders its entries. Unlike Jellyfin's `ItemSort` (release date,
/// rating, …), an SMB directory carries only what the filesystem records — a name and two
/// timestamps — so the field set is deliberately small. Folder/file partitioning is NOT part of
/// the sort: `FileSource.browse` keeps folders in their own array, always above media, and this
/// only orders entries WITHIN a group.
public struct BrowseSort: Sendable, Hashable {
    public enum Field: Sendable, Hashable, CaseIterable {
        case name
        case dateModified
        case dateCreated

        /// The order a field reads best in by default: names A→Z, dates newest-first. Picking a
        /// field adopts this so a carried-over direction can't silently flip meaning ("Newest" → "Z to A").
        public var naturalDirection: Direction {
            switch self {
            case .name: .ascending
            case .dateModified, .dateCreated: .descending
            }
        }
    }

    public enum Direction: Sendable, Hashable, CaseIterable {
        case ascending
        case descending
    }

    public var field: Field
    public var direction: Direction

    public init(field: Field, direction: Direction) {
        self.field = field
        self.direction = direction
    }

    /// Newest-created first — surfaces freshly-added media at the top of a share. A folder where no
    /// entry has a created date is ordered by modified date instead (`applied(to:)`).
    public static let `default` = BrowseSort(field: .dateCreated, direction: .descending)
}

extension BrowseSort {
    /// Orders entries by the selected field/direction. A missing timestamp is treated as unknown and
    /// always sorts LAST (in either direction) so dateless rows don't masquerade as the newest or
    /// oldest; equal keys fall back to name A→Z, and names equal but for case to their exact
    /// spelling, so the order never depends on the order the share listed them in.
    public func sorted(_ entries: [FileEntry]) -> [FileEntry] {
        entries.sorted(by: precedes)
    }

    private func precedes(_ a: FileEntry, _ b: FileEntry) -> Bool {
        switch field {
        case .name:
            return orderedByName(a, b)
        case .dateModified:
            return orderedByDate(a.modifiedAt, b.modifiedAt, a, b)
        case .dateCreated:
            return orderedByDate(a.createdAt, b.createdAt, a, b)
        }
    }

    private func orderedByName(_ a: FileEntry, _ b: FileEntry) -> Bool {
        let cmp = a.name.localizedCaseInsensitiveCompare(b.name)
        guard cmp != .orderedSame else { return a.name < b.name }
        return direction == .ascending ? cmp == .orderedAscending : cmp == .orderedDescending
    }

    private func orderedByDate(_ lhs: Date?, _ rhs: Date?, _ a: FileEntry, _ b: FileEntry) -> Bool {
        switch (lhs, rhs) {
        case let (l?, r?):
            guard l != r else { return nameAscending(a, b) }   // tie-break by name
            return direction == .ascending ? l < r : l > r
        case (.some, .none):
            return true                                         // known date before unknown
        case (.none, .some):
            return false                                        // unknown after known
        case (.none, .none):
            return nameAscending(a, b)
        }
    }

    /// The sort a folder of `entries` is ordered by: this one, except that a folder where no entry
    /// has a created date (a WebDAV server that keeps none) is ordered by modified date instead.
    public func applied(to entries: [FileEntry]) -> BrowseSort {
        guard field == .dateCreated, !entries.isEmpty, entries.allSatisfy({ $0.createdAt == nil }) else { return self }
        return BrowseSort(field: .dateModified, direction: direction)
    }

    private func nameAscending(_ a: FileEntry, _ b: FileEntry) -> Bool {
        let cmp = a.name.localizedCaseInsensitiveCompare(b.name)
        return cmp == .orderedSame ? a.name < b.name : cmp == .orderedAscending
    }
}
