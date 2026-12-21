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
    /// Attach to the header that names the page. Uses a `ViewModifier` so observing
    /// `reveal.titleBottom` doesn't invalidate the host screen's `body`.
    func barTitleHeader(_ reveal: BarTitleReveal) -> some View {
        modifier(BarTitleHeaderModifier(reveal: reveal))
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
                    BarTitleLabel(title: title, reveal: reveal)
                }
            }
        #endif
    }
}

private struct BarTitleHeaderModifier: ViewModifier {
    let reveal: BarTitleReveal

    func body(content: Content) -> some View {
        let titleBottom = reveal.titleBottom
        content.onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < titleBottom } action: {
            reveal.isHeaderUnderBar = $0
        }
    }
}

#if !os(tvOS)
private struct BarTitleLabel: View {
    let title: String
    let reveal: BarTitleReveal

    var body: some View {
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
