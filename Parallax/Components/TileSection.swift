import SwiftUI
import ParallaxFeatures

/// A titled group in a wall: a kind of search result, a server's favorites, a folder's videos.
struct TileSection<Content: View>: View {
    let heading: SectionHeading
    @ViewBuilder let content: Content

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        VStack(alignment: .leading, spacing: AppLayout.focusSafeHeaderGap(idiom: idiom)) {
            HStack(spacing: Space.s8) {
                Text(heading.title).font(.mediaSectionTitle)
                if let count = heading.count {
                    Text("\(count)").font(.sectionCount).foregroundStyle(Color.secondaryLabel)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(heading.accessibilityLabel)
            .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
