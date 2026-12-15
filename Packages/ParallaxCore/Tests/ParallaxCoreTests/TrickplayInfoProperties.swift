import Foundation
import ParallaxCore
import ParallaxCoreTestSupport
import Testing

/// Pure addressing and resolution-selection invariants for `TrickplayInfo`.
@Suite("TrickplayInfo properties")
struct TrickplayInfoProperties {
    @Test("cell addressing stays in tile and pixel bounds for any time, grid, and count")
    func cellAddressingInvariants() throws {
        var rng = SeededGenerator(seed: 0x5452_4943_4B50)
        for _ in 0..<2_000 {
            let width = Int.random(in: 16...640, using: &rng)
            let height = Int.random(in: 9...360, using: &rng)
            let tileWidth = Int.random(in: 1...20, using: &rng)
            let tileHeight = Int.random(in: 1...20, using: &rng)
            let thumbnailCount = Int.random(in: 1...5_000, using: &rng)
            let interval = Int.random(in: 100...30_000, using: &rng)

            let info = try #require(TrickplayInfo(
                width: width, height: height, tileWidth: tileWidth, tileHeight: tileHeight,
                thumbnailCount: thumbnailCount, intervalMilliseconds: interval
            ))

            let durationSeconds = Double(thumbnailCount * interval) / 1000.0
            let probes: [Double] = [
                -100, -0.001, 0, .nan, .infinity, -.infinity,
                Double(interval) / 1000.0 - 0.0001,
                Double(interval) / 1000.0,
                durationSeconds * 0.5,
                durationSeconds,
                durationSeconds * 2,
                Double.random(in: 0...(durationSeconds * 1.5), using: &rng),
            ]
            for seconds in probes {
                let cell = info.cell(atSeconds: seconds)
                #expect((0..<thumbnailCount).contains(cell.thumbnailIndex))
                #expect((0..<info.tileCount).contains(cell.tileIndex))
                #expect((0..<tileWidth).contains(cell.column))
                #expect((0..<tileHeight).contains(cell.row))
                #expect(cell.pixelWidth == width)
                #expect(cell.pixelHeight == height)
                #expect(cell.pixelOriginX >= 0 && cell.pixelOriginX + cell.pixelWidth <= tileWidth * width)
                #expect(cell.pixelOriginY >= 0 && cell.pixelOriginY + cell.pixelHeight <= tileHeight * height)
                // Round-trip: tileIndex * perTile + row * tileWidth + column == thumbnailIndex.
                #expect(cell.tileIndex * info.thumbnailsPerTile + cell.row * tileWidth + cell.column == cell.thumbnailIndex)
            }
        }
    }

    @Test("cell index is monotonic with time")
    func cellIndexIsMonotonic() throws {
        var rng = SeededGenerator(seed: 0x5452_4943_4B51)
        for _ in 0..<500 {
            let info = try #require(TrickplayInfo(
                width: 320, height: 180,
                tileWidth: Int.random(in: 1...12, using: &rng),
                tileHeight: Int.random(in: 1...12, using: &rng),
                thumbnailCount: Int.random(in: 1...2_000, using: &rng),
                intervalMilliseconds: Int.random(in: 500...15_000, using: &rng)
            ))
            let a = Double.random(in: -5...20_000, using: &rng)
            let b = Double.random(in: -5...20_000, using: &rng)
            let low = min(a, b)
            let high = max(a, b)
            #expect(info.cell(atSeconds: low).thumbnailIndex <= info.cell(atSeconds: high).thumbnailIndex)
        }
    }

    @Test("non-positive dimensions, grid, count, or interval are rejected")
    func rejectsNonPositiveInputs() {
        #expect(TrickplayInfo(width: 0, height: 180, tileWidth: 10, tileHeight: 10, thumbnailCount: 10, intervalMilliseconds: 10_000) == nil)
        #expect(TrickplayInfo(width: 320, height: 0, tileWidth: 10, tileHeight: 10, thumbnailCount: 10, intervalMilliseconds: 10_000) == nil)
        #expect(TrickplayInfo(width: 320, height: 180, tileWidth: 0, tileHeight: 10, thumbnailCount: 10, intervalMilliseconds: 10_000) == nil)
        #expect(TrickplayInfo(width: 320, height: 180, tileWidth: 10, tileHeight: -1, thumbnailCount: 10, intervalMilliseconds: 10_000) == nil)
        #expect(TrickplayInfo(width: 320, height: 180, tileWidth: 10, tileHeight: 10, thumbnailCount: 0, intervalMilliseconds: 10_000) == nil)
        #expect(TrickplayInfo(width: 320, height: 180, tileWidth: 10, tileHeight: 10, thumbnailCount: 10, intervalMilliseconds: 0) == nil)
    }

    @Test("selectBest picks the smallest width at least the target, else the widest")
    func resolutionSelectionInvariants() throws {
        var rng = SeededGenerator(seed: 0x5452_4943_4B52)
        #expect(TrickplayInfo.selectBest(from: [], targetPixelWidth: 320) == nil)
        for _ in 0..<1_000 {
            let count = Int.random(in: 1...8, using: &rng)
            let widths = (0..<count).map { _ in Int.random(in: 80...1920, using: &rng) }
            let sets = try widths.map { w in
                try #require(TrickplayInfo(
                    width: w, height: max(1, w * 9 / 16), tileWidth: 10, tileHeight: 10,
                    thumbnailCount: 100, intervalMilliseconds: 10_000
                ))
            }
            let target = Int.random(in: 1...2400, using: &rng)
            let picked = try #require(TrickplayInfo.selectBest(from: sets, targetPixelWidth: target))
            #expect(sets.contains(picked))
            let sufficient = sets.filter { $0.width >= target }
            if let smallestSufficient = sufficient.map(\.width).min() {
                #expect(picked.width == smallestSufficient)
            } else {
                #expect(picked.width == sets.map(\.width).max())
            }
        }
    }
}
