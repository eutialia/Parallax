#if DEBUG
import SwiftUI
import ParallaxFeatures

/// The last chip in the row, and the live debug panel it opens: a sheet on Apple TV and an upright
/// iPhone, a popover where there is width for one. A panel of its own rather than a track menu,
/// because `DebugInfoOverlay` is a List and scrolls itself.
struct PlayerDebugChip: View {
    let vm: PlayerViewModel
    let metrics: PlayerMetrics
    @Binding var isOpen: Bool

    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        #if os(tvOS)
        chip.sheet(isPresented: $isOpen) { panel }
        #else
        chip
            .popover(isPresented: shown(whenRegular: true)) {
                panel.preferredColorScheme(.dark).presentationBackground(.clear)
            }
            .sheet(isPresented: shown(whenRegular: false)) {
                panel
                    .preferredColorScheme(.dark)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(.clear)
            }
        #endif
    }

    private var chip: some View {
        PlayerGlassChip(systemImage: "ladybug", label: nil, isActive: isOpen, metrics: metrics,
                        accessibilityLabel: "Debug info") { isOpen = true }
    }

    #if !os(tvOS)
    private func shown(whenRegular: Bool) -> Binding<Bool> {
        Binding { isOpen && (horizontalSizeClass == .regular) == whenRegular } set: { isOpen = $0 }
    }
    #endif

    private var panel: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        return DebugInfoOverlay(vm: vm) { isOpen = false }
            // A List has no height of its own, and the popover takes the ideal size.
            .frame(idealWidth: 440, idealHeight: 560)
            .frame(maxHeight: 560)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .glassEffect(.regular, in: shape)
            .overlay { shape.hairline(.playerHairline) }
    }
}
#endif
