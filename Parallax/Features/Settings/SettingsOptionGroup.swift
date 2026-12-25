import SwiftUI
import ParallaxFeatures

struct SettingsOptionGroup<Option: SettingsOption, Icon: View>: View {
    var title: String?
    var footer: String?
    let options: [Option]
    let onPick: (Option) -> Void
    @ViewBuilder var icon: (Option) -> Icon

    var body: some View {
        SettingsGroup(title: title, footer: footer) {
            #if os(tvOS)
            // Apple TV's inline picker does not mark the picked row.
            ForEach(options) { option in
                Button { onPick(option) } label: {
                    LabeledContent {
                        if option.isSelected { Image(systemName: "checkmark") }
                    } label: {
                        label(for: option)
                    }
                }
                .accessibilityAddTraits(option.isSelected ? .isSelected : [])
            }
            #else
            Picker(title ?? "", selection: selection) {
                ForEach(options) { option in
                    label(for: option).tag(option.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            #endif
        }
    }

    private func label(for option: Option) -> some View {
        Label { Text(option.title).tvRowTitle() } icon: { icon(option) }
    }

    #if !os(tvOS)
    private var selection: Binding<String?> {
        Binding {
            options.first(where: \.isSelected)?.id
        } set: { id in
            if let option = options.first(where: { $0.id == id }) { onPick(option) }
        }
    }
    #endif
}

extension SettingsOptionGroup where Icon == EmptyView {
    init(title: String? = nil, footer: String? = nil, options: [Option], onPick: @escaping (Option) -> Void) {
        self.init(title: title, footer: footer, options: options, onPick: onPick, icon: { _ in EmptyView() })
    }
}
