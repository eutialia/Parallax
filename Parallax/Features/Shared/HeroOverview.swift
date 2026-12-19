import SwiftUI
import ParallaxJellyfin
import ParallaxCore

// MARK: - Hero

/// Hero overview that shrinks its line count to the space the foreground cap leaves. `ViewThatFits`
/// tries 3→1 lines (5→1 on tv) and renders the tallest that fits the height the column proposes, so a roomy band
/// shows more of the blurb and a tight one shows less — the rest truncates with an ellipsis. Used in
/// the hero foreground's flexible subtitle slot (the fixed title/actions hold their size).
struct AdaptiveHeroOverview: View {
    let text: String

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        ViewThatFits(in: .vertical) {
            if idiom == .tv {
                line(5)
                line(4)
            }
            line(3)
            line(2)
            line(1)
        }
        .frame(maxWidth: HeroMetrics.overviewMaxWidth(idiom: idiom), alignment: .leading)
    }

    private func line(_ limit: Int) -> some View {
        Text(text)
            .font(.heroOverview(compact: idiom == .compact))
            .foregroundStyle(.white)
            .lineLimit(limit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            // Wide band carries no veil — the blurb wears the subtitle-style contour instead.
            .heroTypeContour(idiom: idiom)
    }
}
