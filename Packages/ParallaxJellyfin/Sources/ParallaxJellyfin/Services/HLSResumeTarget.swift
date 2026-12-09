import Foundation

/// Picks the Jellyfin HLS variant and segment covering a playback offset.
///
/// Jellyfin's fMP4 HLS endpoint starts ffmpeg at timestamp 0 when a client requests the init file
/// (`-1.mp4`) before any media segment, then kills and restarts ffmpeg when the resume segment
/// arrives (jellyfin/jellyfin#18758). Resolving the target segment from the playlists lets the
/// client request that segment first so only one ffmpeg job runs, at the resume position.
public enum HLSResumeTarget {
    /// The first variant URI declared after an `#EXT-X-STREAM-INF` tag in `masterPlaylist`,
    /// resolved against `masterURL`.
    public static func firstVariantURL(in masterPlaylist: String, relativeTo masterURL: URL) -> URL? {
        var expectsURI = false
        var matched: URL?
        forEachTrimmedLine(in: masterPlaylist) { line in
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                expectsURI = true
                return true
            }
            if line.hasPrefix("#") { return true }
            if expectsURI {
                matched = URL(string: String(line), relativeTo: masterURL)?.absoluteURL
                return false
            }
            return true
        }
        return matched
    }

    /// The segment URI covering `seconds` in `mediaPlaylist` (the first segment whose cumulative
    /// `#EXTINF` duration exceeds `seconds`, or the last segment when `seconds` is at or past the
    /// playlist's total length), resolved against `playlistURL`.
    public static func segmentURL(in mediaPlaylist: String, at seconds: Double, relativeTo playlistURL: URL) -> URL? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        var elapsed: Double = 0
        var pendingDuration: Double?
        var lastURI: Substring?
        var matched: URL?

        forEachTrimmedLine(in: mediaPlaylist) { line in
            if line.hasPrefix("#EXTINF:") {
                let value = trimASCIIWhitespace(line.dropFirst("#EXTINF:".count).prefix { $0 != "," })
                if let duration = Double(value), duration.isFinite, duration > 0 {
                    pendingDuration = duration
                } else {
                    pendingDuration = nil
                }
                return true
            }
            if line.hasPrefix("#") { return true }
            guard let duration = pendingDuration else { return true }
            pendingDuration = nil
            lastURI = line
            if elapsed + duration > seconds {
                matched = URL(string: String(line), relativeTo: playlistURL)?.absoluteURL
                return false
            }
            elapsed += duration
            return true
        }

        return matched ?? lastURI.flatMap { URL(string: String($0), relativeTo: playlistURL)?.absoluteURL }
    }

    /// Walks non-empty lines directly over UTF-8 bytes so large VOD playlists (thousands of
    /// segments) do not decode every grapheme cluster or allocate a line array before matching.
    private static func forEachTrimmedLine(in text: String, _ body: (Substring) -> Bool) {
        let utf8 = text.utf8
        var index = utf8.startIndex
        let end = utf8.endIndex
        while index < end {
            var lineEnd = index
            while lineEnd < end {
                let byte = utf8[lineEnd]
                if byte == 0x0A || byte == 0x0D { break }
                utf8.formIndex(after: &lineEnd)
            }
            let line = trimASCIIWhitespace(text[index..<lineEnd])
            if !line.isEmpty, !body(line) { return }
            index = lineEnd
            if index < end {
                let sep = utf8[index]
                utf8.formIndex(after: &index)
                if sep == 0x0D, index < end, utf8[index] == 0x0A {
                    utf8.formIndex(after: &index)
                }
            }
        }
    }

    private static func trimASCIIWhitespace(_ slice: Substring) -> Substring {
        let utf8 = slice.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end, utf8[start] == 0x20 || utf8[start] == 0x09 {
            utf8.formIndex(after: &start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            let byte = utf8[prev]
            if byte != 0x20 && byte != 0x09 { break }
            end = prev
        }
        return slice[start..<end]
    }
}
