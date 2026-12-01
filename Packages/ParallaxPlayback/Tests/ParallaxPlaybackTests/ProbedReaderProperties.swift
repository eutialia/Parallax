import Foundation
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
@testable import ParallaxPlayback

@Suite("ProbedReader — properties")
struct ProbedReaderProperties {
    /// Reads that start in, cross, follow and miss what earlier ones kept, and reach the file's
    /// end and past it.
    @Test("every read gives the bytes the file holds there, whatever was read and kept before it")
    func readsGiveTheFilesBytes() async throws {
        let seed = UInt64(0x7072_6F62_6564)
        var generator = SeededGenerator(seed: seed)
        for _ in 0..<60 {
            let size = Int.random(in: 1...4000, using: &generator)
            let file = Data((0..<size).map { _ in UInt8.random(in: 0...255, using: &generator) })
            let reader = ProbedReader(InMemoryRandomAccessReader(data: file))
            let asksSize = Bool.random(using: &generator)
            let kept = Int.random(in: 0...12, using: &generator)
            if asksSize { _ = try await reader.fileSize }
            for read in 0..<24 {
                if read == kept { reader.stopKeeping() }
                let offset = Int.random(in: 0...size + 50, using: &generator)
                let length = Int.random(in: 1...1500, using: &generator)
                let expected = offset < size ? file.subdata(in: offset..<min(offset + length, size)) : Data()

                let data = try await reader.read(offset: UInt64(offset), length: length)

                #expect(data == expected, "seed \(seed): \(length) bytes at \(offset) of \(size), read \(read)")
            }
        }
    }
}
