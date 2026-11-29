import Foundation
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import ParallaxFileBrowseTestSupport

/// Directory-entry builders shared by every listing-driven suite (file source, browse sort,
/// subtitle finder). Hand-writing `FileEntry(name:isDirectory:size:modifiedAt:)` per
/// fixture buried the one field a test actually varies under four that never change.
enum SMBEntry {

    /// A regular file. Non-zero `size` by default — zero is the "incomplete stub" case that
    /// `browse` deliberately drops, so it has to be asked for explicitly.
    static func file(
        _ name: String,
        size: Int64 = 1,
        modified: Date? = nil,
        created: Date? = nil
    ) -> FileEntry {
        FileEntry(name: name, isDirectory: false, size: size, modifiedAt: modified, createdAt: created)
    }

    /// A subdirectory.
    static func dir(
        _ name: String,
        modified: Date? = nil,
        created: Date? = nil
    ) -> FileEntry {
        FileEntry(name: name, isDirectory: true, size: 0, modifiedAt: modified, createdAt: created)
    }
}

/// A share whose every folder lists `entries`.
func cannedShare(_ entries: [FileEntry], share: String = "Media") -> any FileShare {
    let server = InMemorySMBServer(clock: TestClock())
    server.setListingOutcome(.entries(entries))
    return server.connections().share(SMBCredentials(host: "nas", username: "", password: ""), share)
}

/// A `FileSource` over a canned listing.
func makeFileSource(_ entries: [FileEntry], share: String = "Media") -> FileSource {
    FileSource(share: cannedShare(entries, share: share))
}

/// A `SidecarSubtitleFinder` over a canned listing.
func makeSubtitleResolver(_ entries: [FileEntry], share: String = "Media") -> SidecarSubtitleFinder {
    SidecarSubtitleFinder(share: cannedShare(entries, share: share))
}

extension SidecarSubtitle {
    var fileName: String { String(path.split(separator: "/").last ?? "") }
}
