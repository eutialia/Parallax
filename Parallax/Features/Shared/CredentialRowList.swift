#if os(tvOS)
import SwiftUI
import ParallaxFeatures
import UIKit

/// One credential a `CredentialRowList` collects: a label, a binding to its value, and the keyboard
/// configuration the editing field uses.
struct CredentialRow: Identifiable {
    let id: String
    let title: String
    let placeholder: String
    let text: Binding<String>
    var isSecure: Bool = false
    var keyboard: UIKeyboardType = .default
    /// Drives Password AutoFill / the QuickType bar over the Continuity / Remote keyboard for
    /// `.username`/`.password` rows. Left nil (file-server rows) it's a no-op.
    var textContentType: UITextContentType?
}

/// tvOS credential entry: each field is a row of the settings list showing its value, and
/// selecting it raises the system keyboard for that field. A system `TextField` is not used
/// because it draws its own platter inside the list row's and lifts on focus, and neither can be
/// turned off. A hidden `UITextField` behind each row takes `becomeFirstResponder()`, which is
/// the one call that opens the tvOS keyboard on the first press; SwiftUI's `@FocusState` does not.
struct CredentialRowList: View {
    let rows: [CredentialRow]

    var body: some View {
        ForEach(rows) { CredentialRowButton(row: $0) }
    }
}

private struct CredentialRowButton: View {
    let row: CredentialRow
    /// Set when the row is selected. The host raises the keyboard and clears it.
    @State private var wantsKeyboard = false

    var body: some View {
        SettingsListRow(
            title: row.title,
            value: FormFields.shown(row.text.wrappedValue, placeholder: row.placeholder, isSecure: row.isSecure),
            valueIsPlaceholder: row.text.wrappedValue.isEmpty,
            accessory: .chevron
        ) {
            wantsKeyboard = true
        }
        // In the window so it can become first responder. One point square, because the row
        // over it is translucent and the field's platter and placeholder read through it.
        .background {
            CredentialKeyboardHost(row: row, wantsKeyboard: $wantsKeyboard)
                .frame(width: 1, height: 1)
                .clipped()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - tvOS keyboard host

/// Hosts the hidden `UITextField` behind a credential's row. Selecting the row calls
/// `becomeFirstResponder()` on the field, which raises tvOS's full-screen keyboard for it; typing
/// syncs back to the row's binding; the keyboard's Done commits and returns to the form.
///
/// NOT unit-tested: keyboard presentation depends on the focus engine and the physical remote, which
/// the simulator doesn't reproduce — verified on device, like `TVRemoteInputView`.
private struct CredentialKeyboardHost: UIViewControllerRepresentable {
    let row: CredentialRow
    @Binding var wantsKeyboard: Bool

    func makeUIViewController(context: Context) -> CredentialKeyboardController {
        CredentialKeyboardController(row: row, coordinator: context.coordinator)
    }

    func updateUIViewController(_ controller: CredentialKeyboardController, context: Context) {
        context.coordinator.parent = self
        controller.loadViewIfNeeded()
        controller.syncText(row.text.wrappedValue)
        if wantsKeyboard {
            controller.beginEditing()
            // Clear AFTER this update cycle — never mutate observed state mid-update.
            DispatchQueue.main.async { wantsKeyboard = false }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: CredentialKeyboardHost
        init(_ parent: CredentialKeyboardHost) { self.parent = parent }

        /// Live-sync each keystroke back to the row's binding so the row shows the value.
        @objc func editingChanged(_ field: UITextField) {
            write(field)
        }

        /// Commit (Done) re-syncs as a safety net; `editingChanged` already wrote each keystroke live, so
        /// the binding is current either way — a Menu `.cancelled` does NOT revert (the typed text stays,
        /// and the row keeps showing it). No advance/dismiss to manage.
        func textFieldDidEndEditing(_ field: UITextField, reason: UITextField.DidEndEditingReason) {
            if reason == .committed { write(field) }
        }

        private func write(_ field: UITextField) {
            parent.row.text.wrappedValue = field.text ?? ""
        }
    }
}

private final class CredentialKeyboardController: UIViewController {
    private let field = CredentialHiddenTextField()

    init(row: CredentialRow, coordinator: CredentialKeyboardHost.Coordinator) {
        super.init(nibName: nil, bundle: nil)
        field.delegate = coordinator
        field.addTarget(
            coordinator,
            action: #selector(CredentialKeyboardHost.Coordinator.editingChanged(_:)),
            for: .editingChanged
        )
        field.isSecureTextEntry = row.isSecure
        field.keyboardType = row.keyboard
        field.textContentType = row.textContentType
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.text = row.text.wrappedValue
        // tvOS shows the placeholder as the prompt atop the keyboard, so it carries the row's title;
        // the row keeps `row.placeholder` for its own empty-state hint.
        field.placeholder = row.title
        field.accessibilityLabel = row.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        // The field only has to be in the hierarchy so `becomeFirstResponder` can raise the keyboard.
        field.frame = view.bounds
        field.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(field)
    }

    /// Keep the field in step with the binding (re-opening a filled field shows its value). Not
    /// while it is being edited: the field is the source of truth then, so a binding that lags a
    /// keystroke can't clobber the user's latest input.
    func syncText(_ text: String) {
        if !field.isFirstResponder, field.text != text { field.text = text }
    }

    /// Raise the full-screen keyboard. One hop to the main queue so the field is settled in the
    /// window first (tvOS drops a first-responder set made mid-update); becomeFirstResponder is the
    /// one mechanism that reliably opens the tvOS keyboard.
    func beginEditing() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.view.window != nil else { return }
            // If the field is still first responder from a prior edit (tvOS can keep it across the
            // keyboard scene's commit/dismiss), a bare becomeFirstResponder() no-ops and the editor
            // never re-presents — resign first so re-selecting the SAME row re-opens the keyboard.
            if self.field.isFirstResponder { self.field.resignFirstResponder() }
            _ = self.field.becomeFirstResponder()
        }
    }
}

/// A `UITextField` the remote's focus engine can't land on (so it never shows the giant tvOS field
/// focus-lift on the form) but that still raises the keyboard when made first responder
/// programmatically. `canBecomeFocused` (focus engine) and `canBecomeFirstResponder` (responder chain)
/// are independent: per Apple's docs `becomeFirstResponder()` checks `canBecomeFirstResponder` — left at
/// the `UITextField` default of `true` here — not focusability, then displays the field's input view.
private final class CredentialHiddenTextField: UITextField {
    override init(frame: CGRect) {
        super.init(frame: frame)
        alpha = 0.02            // not 0 — a fully hidden field can refuse first responder
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var canBecomeFocused: Bool { false }
}

#endif
