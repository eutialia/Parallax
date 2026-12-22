import SwiftUI
import ParallaxJellyfin
import ParallaxCore

// MARK: - Hero

/// Hero overview that shrinks its line count to the space the foreground cap leaves. A single
/// flexible `Text` capped at 3 lines (5 on tv) lets SwiftUI lay out as many whole lines as fit in
/// the height `HeroForeground` leaves under `foregroundMaxHeight` and truncate with an ellipsis —
/// avoiding `ViewThatFits`'s 3–5 duplicate text probes that caused 14–37 ms layout spikes during
/// carousel advances.
struct AdaptiveHeroOverview: View {
    let text: String

    @Environment(\.appIdiom) private var idiom

    var body: some View {
        Text(text)
            .font(.heroOverview(compact: idiom == .compact))
            .foregroundStyle(Color.onArt)
            .lineLimit(LineLimit.heroOverview(idiom: idiom))
            .truncationMode(.tail)
            // Wide band carries no veil — the blurb wears the subtitle-style contour instead.
            .heroTypeContour(idiom: idiom)
            .frame(maxWidth: HeroMetrics.overviewMaxWidth(idiom: idiom), alignment: .leading)
    }
}
