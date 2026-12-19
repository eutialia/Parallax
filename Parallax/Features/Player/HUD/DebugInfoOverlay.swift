#if DEBUG
import SwiftUI
import ParallaxFeatures

/// The player's debug panel, asked of the player again every 750 ms while it is open.
struct DebugInfoOverlay: View {
    let vm: PlayerViewModel
    let onClose: () -> Void

    @State private var panel: PlaybackDebugPanel?

    var body: some View {
        DebugPanelList(panel: panel, onClose: onClose)
            .task {
                while !Task.isCancelled {
                    panel = await vm.debugPanel()
                    try? await Task.sleep(for: .milliseconds(750))
                }
            }
    }
}

/// A system list of what the panel says. On tvOS each row is a button that does nothing, because
/// a list there scrolls only by moving focus and plain text takes none.
private struct DebugPanelList: View {
    let panel: PlaybackDebugPanel?
    let onClose: () -> Void

    var body: some View {
        List {
            Group {
                if let panel {
                    Section {
                        line(panel.verdict)
                        if let reason = panel.reason {
                            row(PlaybackDebugPanel.reasonLabel, reason)
                        }
                    } header: {
                        header
                    }
                    if !panel.problems.isEmpty {
                        Section(PlaybackDebugPanel.problemsTitle) {
                            // AVPlayer logs the same error line more than once.
                            ForEach(Array(panel.problems.enumerated()), id: \.offset) { problem in
                                line(problem.element).foregroundStyle(.yellow)
                            }
                        }
                    }
                    ForEach(panel.sections) { section in
                        Section(section.title) {
                            ForEach(section.rows) { row($0.label, $0.value) }
                        }
                    }
                    if !panel.engine.isEmpty {
                        // tvOS has no disclosure group, and room to show the rows.
                        #if os(tvOS)
                        Section(PlaybackDebugPanel.engineTitle) {
                            ForEach(panel.engine) { stacked($0.label, $0.value) }
                        }
                        #else
                        Section {
                            DisclosureGroup(PlaybackDebugPanel.engineTitle) {
                                ForEach(panel.engine) { stacked($0.label, $0.value) }
                            }
                        }
                        #endif
                    }
                } else {
                    Section { ProgressView() } header: { header }
                }
            }
            #if !os(tvOS)
            .listRowInsets(EdgeInsets(top: 5, leading: Space.s12, bottom: 5, trailing: Space.s12))
            #endif
        }
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        .listStyle(.insetGrouped)
        .listSectionSpacing(Space.s8)
        .contentMargins(.horizontal, Space.s12, for: .scrollContent)
        .contentMargins(.vertical, Space.s8, for: .scrollContent)
        .font(.debugOverlay)
        .environment(\.defaultMinListRowHeight, 28)
        .environment(\.defaultMinListHeaderHeight, 0)
        #endif
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack {
            Text(PlaybackDebugPanel.title)
            Spacer()
            // The Menu button closes the sheet on tvOS.
            #if !os(tvOS)
            Button("Close", systemImage: "xmark", action: onClose)
                .labelStyle(.iconOnly)
            #endif
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        focusStop {
            LabeledContent(label) {
                Text(value)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    #if !os(tvOS)
                    .textSelection(.enabled)
                    #endif
            }
        }
    }

    /// For a value too long to share a line with its label.
    private func stacked(_ label: String, _ value: String) -> some View {
        focusStop {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).foregroundStyle(.secondary)
                Text(value).monospacedDigit()
            }
        }
    }

    private func line(_ text: String) -> some View {
        focusStop { Text(text) }
    }

    @ViewBuilder
    private func focusStop<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        #if os(tvOS)
        Button(action: {}, label: content)
        #else
        content()
        #endif
    }
}

#Preview("Debug panel · bridged file", traits: .fixedLayout(width: 440, height: 760)) {
    DebugPanelList(panel: .previewBridged, onClose: {})
        .background(.black)
}
#endif
