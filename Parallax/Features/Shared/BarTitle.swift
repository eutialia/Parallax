import SwiftUI

/// A page whose own header names it keeps the navigation bar's title hidden until that header has
/// scrolled under the bar.
@Observable
@MainActor
final class BarTitleReveal {
    var isHeaderUnderBar = false
    /// The bottom of the bar's title line in window coordinates.
    var titleBottom: CGFloat = 0
}

extension View {
    /// Attach to the header that names the page.
    func barTitleHeader(_ reveal: BarTitleReveal) -> some View {
        let titleBottom = reveal.titleBottom
        return onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < titleBottom } action: {
            reveal.isHeaderUnderBar = $0
        }
    }

    /// The page's name in the bar, shown only once its header is under it.
    @ViewBuilder
    func barTitle(_ title: String, after reveal: BarTitleReveal) -> some View {
        #if os(tvOS)
        navigationTitle(title)
        #else
        navigationTitle(title)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(.barTitle)
                        .lineLimit(1)
                        .opacity(reveal.isHeaderUnderBar ? 1 : 0)
                        .animation(.contentSwap, value: reveal.isHeaderUnderBar)
                        .accessibilityHidden(!reveal.isHeaderUnderBar)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                            reveal.titleBottom = $0
                        }
                }
            }
        #endif
    }
}
