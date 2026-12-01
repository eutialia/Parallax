import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

/// Thumbnail cache file names are these digests, so a change in them orphans every cached
/// thumbnail on every device.
@Suite("SHA-256 digests as hex")
struct Sha256Properties {
    @Test("the digest matches the published FIPS 180 vectors, and any input reads as 64 lowercase hex digits that differ when the bytes do")
    func digests() {
        #expect(Data().sha256Hex == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(Data("abc".utf8).sha256Hex == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8).sha256Hex
            == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")

        var random = SeededGenerator(seed: 0x5A256)
        var seen: [String: Data] = [:]
        for _ in 0..<500 {
            let bytes = Data((0..<Int.random(in: 0...200, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) })
            let digest = bytes.sha256Hex
            #expect(digest.count == 64 && digest.allSatisfy { $0.isHexDigit && !$0.isUppercase }, "\(digest)")
            if let earlier = seen.updateValue(bytes, forKey: digest) { #expect(earlier == bytes) }
        }
    }
}
