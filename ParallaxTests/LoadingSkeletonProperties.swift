import ParallaxCore
import ParallaxFeatures
import SwiftUI
import Testing
@testable import Parallax

@Suite("Loading skeletons")
@MainActor
struct LoadingSkeletonProperties {
    private static let captions: [(lines: Int, text: TileText)] = [
        (0, .poster("Sintel")),
        (1, .underArt("Sintel", leading: nil, trailing: nil)),
        (2, .underArt("Sintel", leading: "2.1 GB", trailing: "14m")),
    ]

    /// At any text size: a stub of another height moves the whole grid when the tiles arrive.
    @Test("a loading tile is as tall as the tile that replaces it", arguments: DynamicTypeSize.allCases)
    func tileKeepsItsHeight(size: DynamicTypeSize) {
        for (lines, text) in Self.captions {
            let loading = height(MediaTileSkeleton(metadataLines: lines), at: size)
            let loaded = height(MediaTile(text: text, artwork: .none, aspectRatio: MediaImage.poster), at: size)
            #expect(abs(loading - loaded) < 0.5, "\(lines) lines: \(loading) then \(loaded)")
        }
    }

    private func height(_ tile: some View, at size: DynamicTypeSize) -> CGFloat {
        let host = UIHostingController(rootView: tile.frame(width: 140).dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: 140, height: 2000)).height
    }
}
