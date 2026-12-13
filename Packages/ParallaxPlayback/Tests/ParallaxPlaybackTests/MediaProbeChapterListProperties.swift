import Foundation
import Testing
import ParallaxCoreTestSupport
@testable import ParallaxPlayback

/// An MP4's `chpl` chapter list, written as Nero's muxer and ffmpeg write it and read back.
@Suite("MediaProbe — the chpl chapter list")
struct MediaProbeChapterListProperties {
    private static func box(_ type: String, _ body: Data) -> Data {
        withUnsafeBytes(of: UInt32(body.count + 8).bigEndian) { Data($0) } + Data(type.utf8) + body
    }

    /// The body of a `chpl` box that lists `chapters`, each start counted in 100 ns.
    private static func list(_ chapters: [(start: UInt64, name: String)], version: UInt8) -> Data {
        chapters.reduce(Data([version, 0, 0, 0]) + (version == 0 ? Data() : Data(count: 4)) + Data([UInt8(chapters.count)])) {
            let title = Data($1.name.utf8)
            return $0 + withUnsafeBytes(of: $1.start.bigEndian) { Data($0) } + Data([UInt8(title.count)]) + title
        }
    }

    private static func list(_ chapters: [StoredChapter], version: UInt8) -> Data {
        list(chapters.map { (UInt64($0.start / 100), $0.name ?? "") }, version: version)
    }

    /// A `moov` whose `udta` holds a `chpl` box with `list` in it, among boxes the reader has to pass.
    private static func moov(holding list: Data) -> Data {
        box("moov", box("mvhd", Data(count: 100)) + box("udta", box("meta", Data(count: 12)) + box("chpl", list)))
    }

    private static func chapters(_ random: inout SeededGenerator) -> [StoredChapter] {
        (0..<Int.random(in: 0...40, using: &random)).map { _ in
            StoredChapter(
                // The list counts in 100 ns.
                start: Int64.random(in: 0...36_000_000_000_0, using: &random) * 100,
                name: ["", "Opening", "第二章", String(repeating: "x", count: 255)].randomElement(using: &random)!)
        }
    }

    @Test("a list written in either version reads back as the chapters written")
    func listReadsBack() {
        var random = SeededGenerator(seed: 114)
        for run in 0..<500 {
            let written = Self.chapters(&random)
            let version = UInt8.random(in: 0...1, using: &random)
            #expect(MediaProbe.chapterList(Self.moov(holding: Self.list(written, version: version))) == written, "run \(run)")
        }
    }

    @Test("a file cut short anywhere reads as no chapters or as the chapters written, and never as others")
    func cutFileReadsAsNoneOrAll() {
        var random = SeededGenerator(seed: 115)
        for run in 0..<500 {
            let written = Self.chapters(&random)
            let whole = Self.moov(holding: Self.list(written, version: 1))
            let cut = whole.prefix(Int.random(in: 0..<whole.count, using: &random))
            let read = MediaProbe.chapterList(Data(cut))
            #expect(read.isEmpty || read == written, "run \(run): \(read.count) of \(written.count)")
        }
    }

    @Test("a list that ends before the chapters it counts, in a box of the size it has, reads as no chapters")
    func shortListReadsAsNone() {
        var random = SeededGenerator(seed: 116)
        for run in 0..<500 {
            let written = Self.chapters(&random)
            guard !written.isEmpty else { continue }
            let version = UInt8.random(in: 0...1, using: &random)
            let whole = Self.list(written, version: version)
            let short = whole.prefix(Int.random(in: 0..<whole.count, using: &random))
            #expect(MediaProbe.chapterList(Self.moov(holding: Data(short))).isEmpty, "run \(run): \(short.count) of \(whole.count)")
        }
    }

    @Test("a list with a start too far out to count in nanoseconds reads as no chapters")
    func startPastTheClockReadsAsNone() {
        var random = SeededGenerator(seed: 117)
        for run in 0..<200 {
            let limit = UInt64(Int64.max / 100)
            let starts = [0, 10_000_000, [limit + 1, .max, .random(in: limit + 1 ... .max, using: &random)].randomElement(using: &random)!]
                .shuffled(using: &random)
            let list = Self.list(starts.map { ($0, "Opening") }, version: UInt8.random(in: 0...1, using: &random))
            #expect(MediaProbe.chapterList(Self.moov(holding: list)).isEmpty, "run \(run)")
            let kept = Self.list([(limit, "Last")], version: 0)
            #expect(MediaProbe.chapterList(Self.moov(holding: kept)) == [StoredChapter(start: Int64(limit) * 100, name: "Last")])
        }
    }

    @Test("a moov with no list reads as no chapters")
    func noList() {
        #expect(MediaProbe.chapterList(Self.box("moov", Self.box("mvhd", Data(count: 100)))).isEmpty)
    }
}
