import Foundation
import ParallaxCoreTestSupport
import ParallaxJellyfin
import Testing

/// Pure HLS playlist parsing properties for Jellyfin resume pre-warming.
@Suite("HLS resume target properties")
struct HLSResumeTargetProperties {
    private static let masterBase = URL(string: "https://jellyfin.test/videos/abc/master.m3u8?ApiKey=tok")!
    private static let variantBase = URL(string: "https://jellyfin.test/videos/abc/main.m3u8?ApiKey=tok")!

    @Test("the first variant after EXT-X-STREAM-INF wins regardless of extra variants, comments, blank lines or line endings")
    func firstVariantWins() {
        var generator = SeededGenerator(seed: 0x51A7)
        for _ in 0..<80 {
            let newline = Bool.random(using: &generator) ? "\r\n" : "\n"
            let variantCount = Int.random(in: 1...4, using: &generator)
            let token = "tok\(Int.random(in: 1...9999, using: &generator))"
            let firstRel = "main.m3u8?PlaySessionId=ps\(Int.random(in: 1...999, using: &generator))&ApiKey=\(token)"
            var lines = ["#EXTM3U", "#EXT-X-VERSION:6"]
            if Bool.random(using: &generator) { lines.append("") }
            for index in 0..<variantCount {
                let uri = index == 0 ? firstRel : "alt\(index).m3u8?ApiKey=\(token)"
                lines.append("#EXT-X-STREAM-INF:BANDWIDTH=\(4_000_000 - index * 500_000),CODECS=\"hvc1.2.4.L120.B0\"")
                if Bool.random(using: &generator) { lines.append("# comment between tag and uri") }
                lines.append("  \(uri)  ")
            }
            let playlist = lines.joined(separator: newline)

            let resolved = HLSResumeTarget.firstVariantURL(in: playlist, relativeTo: Self.masterBase)

            #expect(resolved == URL(string: "https://jellyfin.test/videos/abc/\(firstRel)"))
        }
    }

    @Test("a master playlist with no variant declaration yields no variant URL")
    func masterWithoutStreamInfReturnsNil() {
        let cases = [
            "",
            "#EXTM3U\nmain.m3u8\n",
            "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\n# only comments\n",
            "#EXTM3U\n#EXTINF:2.0,\nhls1/main/0.mp4\n",
        ]
        for playlist in cases {
            #expect(HLSResumeTarget.firstVariantURL(in: playlist, relativeTo: Self.masterBase) == nil)
        }
    }

    @Test("every finite non-negative offset lands on the unique segment covering it, clamping to the last segment at or past the end")
    func segmentSelectionMatchesCumulativeDuration() {
        var generator = SeededGenerator(seed: 0x7A29)
        for _ in 0..<120 {
            let count = Int.random(in: 1...25, using: &generator)
            let durations = (0..<count).map { _ in Double(Int.random(in: 5...150, using: &generator)) / 10.0 }
            let newline = Bool.random(using: &generator) ? "\r\n" : "\n"
            var lines = [
                "#EXTM3U",
                "#EXT-X-VERSION:6",
                "#EXT-X-MAP:URI=\"hls1/main/-1.mp4?ApiKey=tok\"",
            ]
            for (index, dur) in durations.enumerated() {
                lines.append("#EXTINF:\(dur),")
                lines.append("hls1/main/\(index).mp4?ApiKey=tok")
            }
            lines.append("#EXT-X-ENDLIST")
            let playlist = lines.joined(separator: newline)

            let boundaries = durations.reduce(into: [0.0]) { acc, dur in acc.append(acc.last! + dur) }
            let total = boundaries.last!

            var probes: [Double] = [0, total, total + 42.5]
            for index in 0..<count {
                let start = boundaries[index]
                let end = boundaries[index + 1]
                probes.append(start)
                probes.append(start + (end - start) * 0.5)
            }

            for seconds in probes {
                let expectedIndex = (0..<count).first { boundaries[$0 + 1] > seconds } ?? (count - 1)
                let expected = URL(string: "https://jellyfin.test/videos/abc/hls1/main/\(expectedIndex).mp4?ApiKey=tok")
                let actual = HLSResumeTarget.segmentURL(in: playlist, at: seconds, relativeTo: Self.variantBase)
                #expect(actual == expected)
            }
        }
    }

    @Test("non-positive, infinite, or empty media playlists yield no segment URL")
    func invalidMediaPlaylistsReturnNil() {
        let valid = "#EXTM3U\n#EXTINF:2.0,\nhls1/main/0.mp4\n"
        #expect(HLSResumeTarget.segmentURL(in: valid, at: -0.1, relativeTo: Self.variantBase) == nil)
        #expect(HLSResumeTarget.segmentURL(in: valid, at: .nan, relativeTo: Self.variantBase) == nil)
        #expect(HLSResumeTarget.segmentURL(in: valid, at: .infinity, relativeTo: Self.variantBase) == nil)

        let invalidPlaylists = [
            "",
            "#EXTM3U\n#EXT-X-MAP:URI=\"hls1/main/-1.mp4\"\n",
            "#EXTM3U\nhls1/main/0.mp4\n",
            "#EXTM3U\n#EXTINF:0,\nhls1/main/0.mp4\n",
            "#EXTM3U\n#EXTINF:-2.0,\nhls1/main/0.mp4\n",
            "#EXTM3U\n#EXTINF:bogus,\nhls1/main/0.mp4\n",
        ]
        for playlist in invalidPlaylists {
            #expect(HLSResumeTarget.segmentURL(in: playlist, at: 10, relativeTo: Self.variantBase) == nil)
        }
    }
}
