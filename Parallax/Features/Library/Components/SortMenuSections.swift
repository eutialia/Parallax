#if !os(tvOS)
import SwiftUI
import ParallaxFeatures

/// A sort menu's shared top: the direction pair as the Photos-style tile row (a `ControlGroup`
/// inside a `Menu` renders each option as a tile with its icon above its title, the selected one
/// in a pill), then the fields as an inline picker.
struct SortMenuSections<Field: Hashable & Sendable, Direction: Hashable & Sendable>: View {
    let menu: SortMenu<Field, Direction>
    let onSelectField: (Field) -> Void
    let onSelectDirection: (Direction) -> Void

    var body: some View {
        ControlGroup {
            ForEach(menu.directions) { option in
                Toggle(isOn: Binding(get: { menu.direction == option.value },
                                     set: { _ in onSelectDirection(option.value) })) {
                    Label(option.title, systemImage: option.systemImage)
                }
            }
        }
        Picker(SortMenu<Field, Direction>.fieldPickerTitle, selection: Binding(get: { menu.field }, set: onSelectField)) {
            ForEach(menu.fields) { Text($0.title).tag($0.value) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}
#endif
