import Foundation

extension MediaProbe {
    /// The chapters of `moov/udta/chpl`, the list Nero's muxer and MP4Box write. Empty for a
    /// file with no list, and for a list that ends before the chapters it counts.
    ///
    /// The box holds a version byte and three of flags, four reserved bytes when the version
    /// is not zero, a count in one byte, and for each chapter its start in 100 ns units in
    /// eight bytes, the length of its title in one byte, and the title in UTF-8.
    static func chapterList(_ moov: Data) -> [StoredChapter] {
        guard let moovBox = readBoxHeader(moov, at: 0, limit: moov.count),
              let udta = firstChildBox(moov, type: "udta", in: moovBox.contentStart..<moovBox.boxEnd),
              let chpl = firstChildBox(moov, type: "chpl", in: udta.contentStart..<udta.boxEnd)
        else { return [] }
        let end = min(chpl.boxEnd, moov.count)
        func byte(at offset: Int) -> Int? { offset < end ? Int(moov[moov.startIndex + offset]) : nil }
        guard let version = byte(at: chpl.contentStart) else { return [] }
        var offset = chpl.contentStart + (version == 0 ? 4 : 8)
        guard let count = byte(at: offset) else { return [] }
        offset += 1
        var chapters: [StoredChapter] = []
        for _ in 0..<count {
            guard offset + 9 <= end, let length = byte(at: offset + 8), offset + 9 + length <= end else { return [] }
            let start = readUInt64BE(moov, at: offset)
            guard start <= UInt64(Int64.max / 100) else { return [] }
            let title = moov[moov.startIndex + offset + 9..<moov.startIndex + offset + 9 + length]
            chapters.append(StoredChapter(start: Int64(start) * 100, name: String(decoding: title, as: UTF8.self)))
            offset += 9 + length
        }
        return chapters
    }
}
