import SwiftUI
import ParallaxFeatures

/// A titled group of content within a scrolling wall — a heading, an optional count, then whatever
/// the caller draws beneath it.
///
/// Shared by the search results (Shows / Movies / Episodes) and the Favorites wall (one section per
/// server). Title-cased rather than uppercased, because Favorites' headings are server names the
/// user typed: shouting "LIVING ROOM" back at them is wrong in a way that "FOLDERS" isn't. That's
/// also why `FileBrowseView` keeps its own uppercase `FileBrowseSection` — those headings are category
/// labels, a different kind of word, and folding them in here would only serve tidiness.
///
/// Takes plain content rather than owning a grid: the two callers need different column counts per
/// section (search mixes poster and landscape rows), and Favorites needs to swap the grid for a
/// failure row.
struct GridSection<Content: View>: View {
    /// The title, the count beside it, and what VoiceOver reads for the two.
    let heading: SectionHeading
    @ViewBuilder let content: Content

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        // tvOS: leave focus-safe headroom under the title (see `AppLayout.focusSafeHeaderGap`,
        // same idiom as `MetadataRow`'s shelf header, tuned separately for this grid's taller tiles).
        VStack(alignment: .leading, spacing: AppLayout.focusSafeHeaderGap(idiom: idiom)) {
            HStack(spacing: 6) {
                Text(heading.title).font(.cardHeaderTitle)
                if let count = heading.count {
                    Text("\(count)").font(.subheadline).foregroundStyle(Color.secondaryLabel)
                }
            }
            // One header stop: VoiceOver reads "Shows, 5 results" instead of "Shows" then a stray
            // "5" as a separate element.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(heading.accessibilityLabel)
            .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
