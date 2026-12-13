import Foundation
import Testing
import ParallaxCoreTestSupport
@testable import ParallaxPlayback

/// The detail line each audio option of a file takes from the file's tracks.
@Suite("AVKit audio option details")
struct AVKitAudioDetailProperties {
    private static func code(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
    private static let formats: [(code: String, name: String)] = [
        ("aac ", "AAC"), ("aach", "AAC"), ("aacp", "AAC"), ("aacl", "AAC"), ("aace", "AAC"),
        ("ac-3", "Dolby Digital"), ("ec-3", "Dolby Digital+"), ("alac", "ALAC"), ("flac", "FLAC"),
        (".mp3", "MP3"), (".mp2", "MP2"), ("lpcm", "PCM"),
    ]
    private static let layouts = [(1, "Mono"), (2, "Stereo"), (6, "5.1"), (8, "7.1")]

    @Test("options that pair with the tracks by place each read their own track's codec and channels, and any other pairing gives no details")
    func detailsFollowTheirTracks() {
        var random = SeededGenerator(seed: 114)
        for run in 0..<2000 {
            let picks = (0..<Int.random(in: 1...5, using: &random)).map { _ in
                (Self.formats.randomElement(using: &random)!, Self.layouts.randomElement(using: &random)!)
            }
            let tracks = picks.map { AVKitTrackNaming.AudioFormat(subType: Self.code($0.0.code), channels: $0.1.0) }
            var options = tracks.map { [$0.subType] }

            #expect(AVKitTrackNaming.audioDetails(of: tracks, pairedWith: options) == picks.map { "\($0.0.name) · \($0.1.1)" },
                    "run \(run)")

            // One option fewer, one more, or one that names another format than its track's.
            switch Int.random(in: 0..<3, using: &random) {
            case 0: options.removeLast()
            case 1: options.append([Self.code("aac ")])
            default:
                let place = Int.random(in: options.indices, using: &random)
                options[place] = [Self.code(Self.formats.first { Self.code($0.code) != tracks[place].subType }!.code)]
            }
            #expect(AVKitTrackNaming.audioDetails(of: tracks, pairedWith: options) == nil, "run \(run)")
        }
    }

    @Test("a track that does not say how many channels it has reads its codec alone")
    func unknownChannels() {
        #expect(AVKitTrackNaming.audioDetails(
            of: [.init(subType: Self.code("ac-3"), channels: 0)], pairedWith: [[Self.code("ac-3")]]) == ["Dolby Digital"])
    }
}
